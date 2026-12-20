import 'dart:async';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../ble/g2_connection.dart';
import '../glass/calibration_probe.dart';
import '../glass/g2_decision_plan.dart';
import '../glass/g2_driver.dart' show g2DriverProfile;
import '../glass/g2_page_plan.dart';
import '../glass/hud_compiler.dart';
import '../glass/hud_document.dart';
import '../glass/page_layout.dart';
import '../protocol/g2_protocol.dart' show G2ImageContainer, G2TextContainer;

/// B0b calibration probe runner (docs/glass-driver/PHASE_B_PLAN.md B0b).
///
/// Each entry sends one deterministic probe payload through the existing
/// G2 display path and shows a one-line live status. The wearer observes
/// the glasses; findings are recorded in
/// docs/glass-driver/CALIBRATION.md. Probe payloads never contain personal
/// content, and the logs they emit carry only probe labels and timings.
class CalibrationProbesPage extends StatefulWidget {
  const CalibrationProbesPage({required this.g2, super.key});

  final G2Connection g2;

  @override
  State<CalibrationProbesPage> createState() => _CalibrationProbesPageState();
}

class _CalibrationProbesPageState extends State<CalibrationProbesPage> {
  Timer? _gestureMonitor;
  String _gestureStatus = 'no gesture received yet';
  bool _busy = false;
  final Map<String, String> _status = <String, String>{};
  String _soakConfig = 'img10';

  @override
  void dispose() {
    _gestureMonitor?.cancel();
    super.dispose();
  }

  Future<void> _runSequence(
    String probeId,
    Future<void> Function(void Function(String) status) body,
  ) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _status[probeId] = 'running...';
    });
    try {
      await body((message) {
        if (mounted) {
          setState(() => _status[probeId] = message);
        }
      });
      if (mounted) {
        // Keep a probe's final timing line rather than overwriting it.
        final last = _status[probeId] ?? '';
        setState(
          () => _status[probeId] = last.contains(' ms') || last.startsWith('P25')
              ? last
              : 'sent - record findings in CALIBRATION.md',
        );
      }
    } on Object catch (capture) {
      if (mounted) {
        setState(() => _status[probeId] = 'failed: $capture');
      }
    }
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  Widget _buildProbe({
    required String id,
    required String title,
    required String description,
    required String buttonLabel,
    required Future<void> Function(void Function(String)) body,
    Widget? trailing,
    String? liveStatus,
  }) {
    final status = _status[id];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(description, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            OutlinedButton(
              onPressed: _busy ? null : () => _runSequence(id, body),
              child: Text(buttonLabel),
            ),
            if (trailing != null) ...<Widget>[
              const SizedBox(width: 8),
              trailing,
            ],
          ],
        ),
        if (liveStatus != null) ...<Widget>[
          const SizedBox(height: 4),
          Text(liveStatus, style: Theme.of(context).textTheme.bodySmall),
        ],
        if (status != null) ...<Widget>[
          const SizedBox(height: 4),
          Text(status, style: Theme.of(context).textTheme.bodySmall),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final probeSections = <Widget>[
      _buildProbe(
        id: 'p1',
        title: 'P1 - Intensity ramp',
        description:
            'Eight labeled bands (L15 to L0), wider steps clustered toward '
            'the dim end. Record which bands are perceptibly distinct and '
            'which band reads as a comfortable background.',
        buttonLabel: 'Send ramp',
        body: (status) async {
          status('sending 288x144 ramp...');
          await widget.g2.sendCalibrationImage(
            bitmap: CalibrationProbe.intensityRamp().bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: 'P1 ramp',
          );
        },
      ),
      _buildProbe(
        id: 'p2',
        title: 'P2 - Stroke visibility',
        description:
            'Fifteen labeled rows: levels L11/L7/L4/L2/L0 with 1/2/3 px '
            'strokes on white. Record the minimum legible stroke per level.',
        buttonLabel: 'Send strokes',
        body: (status) async {
          status('sending stroke chart...');
          await widget.g2.sendCalibrationImage(
            bitmap: CalibrationProbe.strokeVisibility().bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: 'P2 strokes',
          );
        },
      ),
      _buildProbe(
        id: 'p3',
        title: 'P3 - textColor levels',
        description:
            'A control page without field 13 first, then five brightness '
            'pages 0 to 4, three seconds apart. Record whether the control '
            'renders and whether any level differs from it.',
        buttonLabel: 'Send level sweep',
        body: (status) async {
          status('sending control page (no field 13)...');
          await widget.g2.sendCalibrationTextPage(
            rawContent: 'P3 CONTROL - no field 13',
            label: 'P3 control',
          );
          await Future<void>.delayed(const Duration(milliseconds: 3000));
          for (var level = 0; level <= 4; level++) {
            status('textColor $level/4 sent');
            await widget.g2.sendCalibrationTextPage(
              rawContent: 'LEVEL $level',
              label: 'P3 level $level',
              textColor: level,
            );
            if (level < 4) {
              await Future<void>.delayed(const Duration(milliseconds: 3000));
            }
          }
        },
      ),
      _buildProbe(
        id: 'p4',
        title: 'P4 - Text over image (zOrderIndex)',
        description:
            'Full-height text over a ramp image. Sends z-order 0 then 1, '
            'three seconds apart. Candidate wire field 11. Record whether '
            'text ever renders over the image.',
        buttonLabel: 'Send overlay pair',
        body: (status) async {
          status('sending z-order 0...');
          await widget.g2.sendCalibrationOverlayPage(
            textZOrderIndex: 0,
            label: 'P4 z0',
          );
          await Future<void>.delayed(const Duration(milliseconds: 3000));
          status('sending z-order 1...');
          await widget.g2.sendCalibrationOverlayPage(
            textZOrderIndex: 1,
            label: 'P4 z1',
          );
        },
      ),
      _buildProbe(
        id: 'p5',
        title: 'P5 - Image transfer timing',
        description:
            'Size sweep first: 64x64, 288x112, and 288x144 images, each '
            'stamped with its size (run 1 only compared identical tiles). '
            'Then four sequential 144x72 tiles. The connection log carries '
            'the measured write time per image.',
        buttonLabel: 'Send size sweep + tiles',
        body: (status) async {
          for (final entry in CalibrationProbe.transferSizeSweep()) {
            final (image, width, height) = entry;
            status('sending ${image.label}...');
            await widget.g2.sendCalibrationImage(
              bitmap: image.bitmap,
              imageWidth: width,
              imageHeight: height,
              label: image.label,
            );
            await Future<void>.delayed(const Duration(milliseconds: 1500));
          }
          final tiles = CalibrationProbe.transferTiles();
          for (var i = 0; i < tiles.length; i++) {
            status('tile ${i + 1}/4 sent');
            await widget.g2.sendCalibrationImage(
              bitmap: tiles[i].bitmap,
              imageWidth: 144,
              imageHeight: 72,
              label: 'P5 tile ${i + 1}',
            );
            if (i < tiles.length - 1) {
              await Future<void>.delayed(const Duration(milliseconds: 1500));
            }
          }
        },
      ),
      _buildProbe(
        id: 'p6',
        title: 'P6 - Safe area borders',
        description:
            'Three 1 px borders at 0/8/16 px insets. Record which insets '
            'stay visible against the panel edge.',
        buttonLabel: 'Send borders',
        body: (status) async {
          status('sending safe-area chart...');
          await widget.g2.sendCalibrationImage(
            bitmap: CalibrationProbe.safeArea().bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: 'P6 safe area',
          );
        },
      ),
      _buildProbe(
        id: 'p7',
        title: 'P7 - Glyph allowlist',
        description:
            'Raw page (no app sanitization) with numbered box-drawing, '
            'arrows, blocks, and bullets (1..n per line, so a missing glyph '
            'can be named). Record which numbered glyphs the firmware '
            'renders and which become boxes or blanks.',
        buttonLabel: 'Send glyph page',
        body: (status) async {
          status('sending glyph page...');
          await widget.g2.sendCalibrationTextPage(
            rawContent: CalibrationProbe.glyphProbeLines.join('\n'),
            label: 'P7 glyphs',
          );
        },
      ),
      _buildProbe(
        id: 'p8',
        title: 'P8 - Raster font legibility',
        description:
            'Bundled 8x8 preview font at 1x/2x/3x. Record the smallest '
            'readable size at normal viewing distance.',
        buttonLabel: 'Send font chart',
        body: (status) async {
          status('sending font chart...');
          await widget.g2.sendCalibrationImage(
            bitmap: CalibrationProbe.rasterFont().bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: 'P8 raster font',
          );
        },
      ),
      _buildProbe(
        id: 'p9',
        title: 'P9 - Hold delivery (codes 9/10)',
        description:
            'Displays a text page, then hold each temple 2 s (skip the ring '
            'when none is paired). The live line shows every decoded event '
            'with its type and consumed flag, including firmware-consumed '
            'ones: a delivered hold appears as hold_start (9) / '
            'hold_release (10). Record whether hold arrives or is consumed.',
        buttonLabel: 'Send hold page',
        body: (status) async {
          status('sending hold page...');
          await widget.g2.sendCalibrationTextPage(
            rawContent: 'HOLD TEST\ntemple then ring, 2 s each',
            label: 'P9 hold',
          );
          _startGestureMonitor();
          status('hold page up - monitor active');
        },
        liveStatus: _gestureStatus,
        trailing: OutlinedButton(
          onPressed: _busy ? null : _resetGestureMonitor,
          child: const Text('Clear monitor'),
        ),
      ),
      _buildProbe(
        id: 'p10',
        title: 'P10 - Image placement',
        description:
            'The ramp at the four corners, then centered with the same '
            'text layout as P1, 2.5 s apart. Record where each ramp lands: '
            'its declared corner, one fixed spot, or shifted.',
        buttonLabel: 'Send corner sweep',
        body: (status) async {
          const corners = <(String, int, int)>[
            ('TL', 0, 0),
            ('TR', 288, 0),
            ('BL', 0, 144),
            ('BR', 288, 144),
          ];
          final ramp = CalibrationProbe.intensityRamp();
          for (final corner in corners) {
            status('corner ${corner.$1} sent');
            await widget.g2.sendCalibrationImage(
              bitmap: ramp.bitmap,
              imageWidth: CalibrationProbe.canvasWidth,
              imageHeight: CalibrationProbe.canvasHeight,
              label: 'P10 ${corner.$1}',
              imageX: corner.$2,
              imageY: corner.$3,
            );
            await Future<void>.delayed(const Duration(milliseconds: 2500));
          }
          status('centered control sent');
          await widget.g2.sendCalibrationImage(
            bitmap: ramp.bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: 'P10 C',
          );
        },
      ),
      _buildProbe(
        id: 'p11',
        title: 'P11 - Mirror orientation',
        description:
            'One unambiguous frame: a solid block in the top-left, a '
            'right-pointing triangle, and the digits 2345. Block on the '
            'right + text reversed = whole-image mirror; block left + '
            'glyphs flipped in place = per-glyph artifact; all normal = '
            'no reproducible mirroring (rerun-2026-12-18 follow-up).',
        buttonLabel: 'Send orientation test',
        body: (status) async {
          status('sending mirror orientation test...');
          final image = CalibrationProbe.mirrorOrientation();
          await widget.g2.sendCalibrationImage(
            bitmap: image.bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: image.label,
          );
        },
      ),
      Text(
        'Design probes (GOLDEN_STANDARD_PROPOSAL.md §6)',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      _buildProbe(
        id: 'p12',
        title: 'P12 - Firmware text level',
        description:
            'Firmware text on the left, raster rows at L15, L11, L8, L6 and '
            'L4 on the right. Record which row matches the brightness of '
            'the firmware text.',
        buttonLabel: 'Send text level',
        body: (status) async {
          status('sending text beside raster swatches...');
          await widget.g2.sendCalibrationImage(
            bitmap: CalibrationProbe.textLevelSwatches().bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            imageX: 288,
            imageY: 0,
            content: 'Text level\nHamburg 0123\nSend it',
            textWidth: 288,
            textHeight: 144,
            label: 'P12 text level',
          );
        },
      ),
      _buildProbe(
        id: 'p13',
        title: 'P13 - Punctuation allowlist',
        description:
            'Five raw lines of indexed punctuation and symbols (p1 to p5). '
            'Record every index that is missing or wrong, per line.',
        buttonLabel: 'Send punctuation',
        body: (status) async {
          status('sending raw punctuation page...');
          await widget.g2.sendCalibrationTextPage(
            rawContent: CalibrationProbe.punctuationProbeLines.join('\n'),
            label: 'P13 punctuation',
          );
        },
      ),
      _buildProbe(
        id: 'p14',
        title: 'P14 - Image compressMode',
        description:
            'Five images, 4 s apart. Each names its own encoding: a raw '
            'control, then mode 1 RLE, mode 1 zlib, mode 2 LZ4 and mode 2 '
            'zlib. Record which names appear. A blank step means the '
            'firmware rejected that pairing.',
        buttonLabel: 'Send compression set',
        body: (status) async {
          final zlib = ZLibCodec(level: 9);
          final variants = <(int, String, Uint8List Function(Uint8List))>[
            (0, 'MODE 0 RAW', (b) => b),
            (1, 'MODE 1 RLE', CalibrationProbe.lvglRleEncode),
            (1, 'MODE 1 ZLIB', (b) => Uint8List.fromList(zlib.encode(b))),
            (2, 'MODE 2 LZ4', CalibrationProbe.lz4BlockEncode),
            (2, 'MODE 2 ZLIB', (b) => Uint8List.fromList(zlib.encode(b))),
          ];
          for (final (mode, name, encode) in variants) {
            final stamp = CalibrationProbe.labeledStamp('P14 $name', <String>[
              'P14',
              name,
              'IF YOU SEE THIS',
              'IT WORKS',
            ]);
            final encoded = encode(stamp.bitmap);
            status(
              'sending $name (${encoded.length} of '
              '${stamp.bitmap.length} bytes)...',
            );
            await widget.g2.sendCalibrationImage(
              bitmap: encoded,
              imageWidth: CalibrationProbe.canvasWidth,
              imageHeight: CalibrationProbe.canvasHeight,
              compressMode: mode,
              label: 'P14 $name',
            );
            await Future<void>.delayed(const Duration(seconds: 4));
          }
        },
      ),
      _buildProbe(
        id: 'p15',
        title: 'P15 - Transfer pacing',
        description:
            'The same 20.8 KB image four times with shorter BLE pauses '
            '(packet/fragment ms: 8/40, 4/40, 0/40, 0/0). Write times are '
            'logged. Record whether every image arrives complete and '
            'unscrambled.',
        buttonLabel: 'Send pacing sweep',
        body: (status) async {
          const steps = <(int, int)>[(8, 40), (4, 40), (0, 40), (0, 0)];
          for (final (packet, fragment) in steps) {
            final stamp = CalibrationProbe.labeledStamp(
              'P15 $packet/$fragment',
              <String>[
                'P15 PACING',
                'PACKET $packet MS',
                'FRAGMENT $fragment MS',
              ],
            );
            status('sending packet $packet ms, fragment $fragment ms...');
            await widget.g2.sendCalibrationImage(
              bitmap: stamp.bitmap,
              imageWidth: CalibrationProbe.canvasWidth,
              imageHeight: CalibrationProbe.canvasHeight,
              packetDelay: Duration(milliseconds: packet),
              fragmentDelay: Duration(milliseconds: fragment),
              label: 'P15 packet $packet fragment $fragment',
            );
            await Future<void>.delayed(const Duration(seconds: 3));
          }
        },
      ),
      _buildProbe(
        id: 'p17',
        title: 'P17 - Image survives rebuild',
        description:
            'Shows an image, waits 4 s, then rebuilds the page with the same '
            'shape and new text but sends no image. Record whether the '
            'image stays, blanks, or comes back corrupted.',
        buttonLabel: 'Send persistence test',
        body: (status) async {
          status('step 1: image before rebuild...');
          await widget.g2.sendCalibrationImage(
            bitmap: CalibrationProbe.labeledStamp('P17 before', <String>[
              'P17 PERSIST',
              'SENT BEFORE',
              'THE REBUILD',
            ]).bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: 'P17 before',
          );
          await Future<void>.delayed(const Duration(seconds: 4));
          status('step 2: same-shape rebuild, no image sent...');
          await widget.g2.sendCalibrationSameShapeRebuild(
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            content: 'Rebuilt same shape no image sent',
            label: 'P17 after',
          );
        },
      ),
      _buildProbe(
        id: 'p20',
        title: 'P20 - Type, icon and texture legibility',
        description:
            'Two pages, 8 s apart, with numbered rows. Page 1 (type): modern '
            'sans vs the pixel face. Page 2: duotone icons, lit strokes, '
            'textures, focus dots. Record unreadable rows, shimmer, and '
            'which style reads better at a glance.',
        buttonLabel: 'Send legibility pages',
        body: (status) async {
          final pages = CalibrationProbe.designLegibilityPages();
          for (var i = 0; i < pages.length; i++) {
            status('sending page ${i + 1} of ${pages.length}...');
            await widget.g2.sendCalibrationImage(
              bitmap: pages[i].bitmap,
              imageWidth: CalibrationProbe.canvasWidth,
              imageHeight: CalibrationProbe.canvasHeight,
              label: pages[i].label,
            );
            if (i < pages.length - 1) {
              await Future<void>.delayed(const Duration(seconds: 8));
            }
          }
        },
      ),
      _buildProbe(
        id: 'p21',
        title: 'P21 - Icon contrast and gesture glyphs',
        description:
            'Columns a to f pair a bright icon tone with a darker body: '
            '15/6, 15/4, 15/3, 15/2, 11/3, 11/2. Row 1 shows gesture glyphs '
            'at 20 px, row 2 at 24 px, row 3 a footer at 16 px. Record the '
            'best column and any glyph that reads poorly.',
        buttonLabel: 'Send contrast page',
        body: (status) async {
          final page = CalibrationProbe.designContrastPage();
          final ms = await widget.g2.sendCalibrationImage(
            bitmap: page.bitmap,
            imageWidth: CalibrationProbe.canvasWidth,
            imageHeight: CalibrationProbe.canvasHeight,
            label: page.label,
          );
          status('sent in $ms ms - record findings');
        },
      ),
      _buildProbe(
        id: 'p22',
        title: 'P22 - LZ4 speed',
        description:
            'The dense P20 type page four times: raw, then LZ4 (mode 2), each '
            'at the default and the fastest pacing. Write times appear '
            'below. Record whether all four render identically.',
        buttonLabel: 'Send LZ4 speed test',
        body: (status) async {
          final raw = CalibrationProbe.designLegibilityPages().first.bitmap;
          final lz4 = CalibrationProbe.lz4BlockEncode(raw);
          final results = <String>[];
          final steps = <(String, Uint8List, int, int, int)>[
            ('raw 8/40', raw, 0, 8, 40),
            ('lz4 8/40', lz4, 2, 8, 40),
            ('raw 0/0', raw, 0, 0, 0),
            ('lz4 0/0', lz4, 2, 0, 0),
          ];
          for (final (name, bytes, mode, packet, fragment) in steps) {
            status('sending $name (${bytes.length} bytes)...');
            final ms = await widget.g2.sendCalibrationImage(
              bitmap: bytes,
              imageWidth: CalibrationProbe.canvasWidth,
              imageHeight: CalibrationProbe.canvasHeight,
              compressMode: mode,
              packetDelay: Duration(milliseconds: packet),
              fragmentDelay: Duration(milliseconds: fragment),
              label: 'P22 $name',
            );
            results.add('$name ${bytes.length} B $ms ms');
            status(results.join(' · '));
            await Future<void>.delayed(const Duration(seconds: 3));
          }
        },
      ),
      _buildProbe(
        id: 'p23',
        title: 'P23 - Multiple containers (C2)',
        description:
            'Turn Agent HUD off first. Five steps, 5 s apart, with a header '
            'line naming each step: (1) header plus tiles 1-2; (2) header '
            'plus tiles 1-4; (3) only the header text changes - do all four '
            'tiles stay?; (4) only tile 3 is replaced with TILE 3 NEW - do '
            'tiles 1, 2 and 4 stay?; (5) tap, swipe and hold on the page and '
            'check the monitor below. Record which tiles showed at each step.',
        buttonLabel: 'Send multi-container test',
        body: (status) async {
          _startGestureMonitor();
          const header = G2TextContainer(
            containerId: 1,
            name: 'p23-head',
            x: 0,
            y: 0,
            width: 576,
            height: 32,
          );
          G2TextContainer headerSays(String text) => G2TextContainer(
            containerId: header.containerId,
            name: header.name,
            x: header.x,
            y: header.y,
            width: header.width,
            height: header.height,
            content: text,
          );
          // Ids 11-14 stay clear of img-10, which the visualizer pulse and
          // the page indicator use.
          G2ImageContainer tile(int index) => G2ImageContainer(
            containerId: 10 + index,
            name: 'p23-img$index',
            x: ((index - 1) % 2) * CalibrationProbe.multiContainerTileWidth,
            y: 32 + ((index - 1) ~/ 2) * CalibrationProbe.multiContainerTileHeight,
            width: CalibrationProbe.multiContainerTileWidth,
            height: CalibrationProbe.multiContainerTileHeight,
          );
          (G2ImageContainer, Uint8List) tileImage(int index) =>
              (tile(index), CalibrationProbe.multiContainerTile(index).bitmap);
          final results = <String>[];
          const pause = Duration(seconds: 5);

          status('step 1: header + 2 tiles...');
          final two = await widget.g2.sendMultiContainerPage(
            texts: <G2TextContainer>[
              G2TextContainer.eventCapture,
              headerSays('P23 STEP 1 - TWO TILES'),
            ],
            images: <(G2ImageContainer, Uint8List)>[tileImage(1), tileImage(2)],
            label: 'P23 step 1',
          );
          results.add('1: ${two.join('/')} ms');
          status(results.join(' · '));
          await Future<void>.delayed(pause);

          status('step 2: header + 4 tiles...');
          final four = await widget.g2.sendMultiContainerPage(
            texts: <G2TextContainer>[
              G2TextContainer.eventCapture,
              headerSays('P23 STEP 2 - FOUR TILES'),
            ],
            images: <(G2ImageContainer, Uint8List)>[
              for (var i = 1; i <= 4; i++) tileImage(i),
            ],
            label: 'P23 step 2',
          );
          results.add('2: ${four.join('/')} ms');
          status(results.join(' · '));
          await Future<void>.delayed(pause);

          status('step 3: header text only...');
          await widget.g2.updateMultiContainerText(
            header.containerId,
            'P23 STEP 3 - TEXT UPDATED',
            label: 'P23 step 3',
          );
          results.add('3: text');
          status(results.join(' · '));
          await Future<void>.delayed(pause);

          status('step 4: tile 3 only...');
          await widget.g2.updateMultiContainerText(
            header.containerId,
            'P23 STEP 4 - TILE 3 REPLACED',
            label: 'P23 step 4 header',
          );
          final one = await widget.g2.updateMultiContainerImage(
            tile(3),
            CalibrationProbe.multiContainerTile(3, updated: true).bitmap,
            label: 'P23 step 4',
          );
          results.add('4: $one ms');
          status(results.join(' · '));
          await Future<void>.delayed(pause);

          await widget.g2.updateMultiContainerText(
            header.containerId,
            'P23 STEP 5 - TAP SWIPE HOLD',
            label: 'P23 step 5',
          );
          results.add('5: try gestures');
          status(results.join(' · '));
        },
        liveStatus: _gestureStatus,
        trailing: OutlinedButton(
          onPressed: _busy ? null : _resetGestureMonitor,
          child: const Text('Clear monitor'),
        ),
      ),
      _buildProbe(
        id: 'p24',
        title: 'P24 - Decision frame (C2)',
        description:
            'Turn Agent HUD off first. The real decision frame: (1) a '
            'three-answer question with bordered answers; (2) the dot cursor '
            'moves down twice and back, one small image each; (3) the '
            'countdown ticks for 10 s; (4) a high-risk confirm with a big '
            'amount, then the cursor arms (dot in a ring); (5) the page stays '
            'up - swipe up and down a few times (do not tap) and check '
            'whether the answer borders chip or stay clean. Record what you '
            'saw at each step.',
        buttonLabel: 'Send decision frame test',
        body: (status) async {
          final g2 = widget.g2;
          final start = DateTime.now();
          PageLayout choice(String selected) =>
              HudCompiler(profile: g2DriverProfile).compile(
                HudDocument(
                  documentId: 'p24-choice',
                  blocks: <HudBlock>[
                    HudChoiceBlock(
                      elementId: HudElementId.parse('ask'),
                      agent: 'Probe',
                      prompt: 'Which summary length?',
                      options: <HudChoiceOption>[
                        for (final o in const ['Short', 'Medium', 'Long'])
                          HudChoiceOption(
                            optionId: HudElementId.parse(o.toLowerCase()),
                            label: o,
                          ),
                      ],
                      selectedOptionId: HudElementId.parse(selected),
                      decisionId: 'p24',
                      ttl: const Duration(seconds: 90),
                    ),
                  ],
                ),
                now: start,
              );
          final risk = HudCompiler(profile: g2DriverProfile).compile(
            HudDocument(
              documentId: 'p24-risk',
              blocks: <HudBlock>[
                HudConfirmBlock(
                  elementId: HudElementId.parse('pay'),
                  agent: 'Probe',
                  prompt: 'Pay vendor ending 0000',
                  confirmLabel: 'Pay vendor',
                  decisionId: 'p24r',
                  risk: HudRisk.high,
                  stakes: 'Amount 240.00',
                  ttl: const Duration(seconds: 90),
                ),
              ],
            ),
            now: start,
          );
          G2PagePlan plan(PageLayout layout) =>
              planG2DecisionPage(layout, pageIndex: 0, now: DateTime.now())!;
          var current = plan(choice('short'));
          var bitmaps = buildG2PlanBitmaps(current);
          final results = <String>[];

          Future<void> sendAll(G2PagePlan p, String label) async {
            current = p;
            bitmaps = buildG2PlanBitmaps(p);
            final ms = await g2.sendMultiContainerPage(
              texts: p.texts,
              images: <(G2ImageContainer, Uint8List)>[
                for (var i = 0; i < p.images.length; i++)
                  (p.images[i].container, bitmaps[i]),
              ],
              label: label,
            );
            results.add('$label ${ms.join('/')} ms');
            status(results.join(' · '));
          }

          // Sends only the images whose pixels changed: what the HUD sink
          // does for a same-shape plan.
          Future<int> sendChanged(G2PagePlan next, String label) async {
            final nextBitmaps = buildG2PlanBitmaps(next);
            var sent = 0;
            for (var i = 0; i < next.images.length; i++) {
              final a = bitmaps[i];
              final b = nextBitmaps[i];
              var same = a.length == b.length;
              for (var j = 0; same && j < a.length; j++) {
                same = a[j] == b[j];
              }
              if (!same) {
                await g2.updateMultiContainerImage(
                  next.images[i].container,
                  b,
                  label: label,
                );
                sent++;
              }
            }
            current = next;
            bitmaps = nextBitmaps;
            return sent;
          }

          status('step 1: three-answer frame...');
          await sendAll(current, '1 frame');
          await Future<void>.delayed(const Duration(seconds: 3));

          status('step 2: cursor moves...');
          var moves = 0;
          for (final focus in const ['medium', 'long', 'short']) {
            moves += await sendChanged(plan(choice(focus)), 'P24 cursor');
            await Future<void>.delayed(const Duration(milliseconds: 1500));
          }
          results.add('2 cursor: $moves image(s) for 3 moves');
          status(results.join(' · '));

          status('step 3: countdown...');
          var ticks = 0;
          for (var i = 0; i < 10; i++) {
            await Future<void>.delayed(const Duration(seconds: 1));
            ticks += await sendChanged(plan(choice('short')), 'P24 tick');
          }
          results.add('3 countdown: $ticks image(s) for 10 ticks');
          status(results.join(' · '));
          await Future<void>.delayed(const Duration(seconds: 2));

          status('step 4: high-risk frame...');
          await sendAll(plan(risk), '4 risk');
          await Future<void>.delayed(const Duration(seconds: 3));
          final armedImages = await sendChanged(
            plan(risk.withArmed('p24r')),
            'P24 arm',
          );
          results.add('4 arm: $armedImages image(s)');
          results.add('5: swipe now, do not tap');
          status(results.join(' · '));
        },
      ),
      _buildProbe(
        id: 'p25',
        title: 'P25 - Image soak (C2)',
        description:
            'Unattended: one page rebuild, then one image update per second '
            'until the right lens fails or 300 updates pass (about 5 min). '
            'Pick one setting per run; run each two or three times. Agent HUD '
            'can stay off: legacy text waits while the probe page is up. '
            'Settings: img-10 (control, the container the audio pulse uses), '
            'id 11 (our container id), 4 images (rotating), id 11 raw (no '
            'LZ4). The status line reports updates to failure.',
        buttonLabel: 'Start image soak',
        trailing: DropdownButton<String>(
          value: _soakConfig,
          onChanged: _busy
              ? null
              : (value) => setState(() => _soakConfig = value ?? 'img10'),
          items: const <DropdownMenuItem<String>>[
            DropdownMenuItem(value: 'img10', child: Text('img-10')),
            DropdownMenuItem(value: 'id11', child: Text('id 11')),
            DropdownMenuItem(value: 'four', child: Text('4 images')),
            DropdownMenuItem(value: 'raw', child: Text('id 11 raw')),
          ],
        ),
        body: (status) async {
          final g2 = widget.g2;
          final config = _soakConfig;
          final four = config == 'four';
          final compress = config != 'raw';
          List<G2ImageContainer> containers() {
            if (four) {
              return <G2ImageContainer>[
                for (var i = 0; i < 4; i++)
                  G2ImageContainer(
                    containerId: 11 + i,
                    name: 'p25-img${i + 1}',
                    x: (i % 2) * 288,
                    y: 64 + (i ~/ 2) * 96,
                    width: 288,
                    height: 96,
                  ),
              ];
            }
            final isTen = config == 'img10';
            return <G2ImageContainer>[
              G2ImageContainer(
                containerId: isTen ? 10 : 11,
                name: isTen ? 'img-10' : 'p25-img',
                x: 144,
                y: 96,
                width: 288,
                height: 96,
              ),
            ];
          }

          final images = containers();
          final startCount = g2.multiContainerImagesSinceConnect;
          await g2.sendMultiContainerPage(
            texts: <G2TextContainer>[
              G2TextContainer.eventCapture,
              G2TextContainer(
                containerId: 1,
                name: 'p25-head',
                x: 0,
                y: 0,
                width: 576,
                height: 32,
                content: 'P25 SOAK $config',
              ),
            ],
            images: <(G2ImageContainer, Uint8List)>[
              for (final c in images) (c, CalibrationProbe.soakTile(0)),
            ],
            label: 'P25 $config rebuild',
          );
          var updates = 0;
          String outcome = 'reached 300';
          for (var n = 1; n <= 300; n++) {
            await Future<void>.delayed(const Duration(seconds: 1));
            if (!g2.isConnected) {
              outcome = 'link lost';
              break;
            }
            final target = images[(n - 1) % images.length];
            try {
              await g2.updateMultiContainerImage(
                target,
                CalibrationProbe.soakTile(n),
                label: 'P25 $config',
                compress: compress,
              );
            } on Object catch (error) {
              outcome = error is StateError &&
                      '$error'.contains('not acknowledged')
                  ? 'ack timeout'
                  : 'stopped: ${error.runtimeType}';
              break;
            }
            updates = n;
            if (n % 10 == 0) {
              status('P25 $config: $updates updates ok...');
            }
          }
          status(
            'P25 $config: $outcome after $updates updates · '
            '${g2.multiContainerImagesSinceConnect - startCount} acked '
            'images this run · '
            '${g2.multiContainerImagesSinceConnect} since connect',
          );
        },
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('B0b calibration probes')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'One probe at a time. Findings go to '
                'docs/glass-driver/CALIBRATION.md.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              for (final section in probeSections) ...<Widget>[
                section,
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _startGestureMonitor() {
    _gestureMonitor?.cancel();
    _gestureMonitor = Timer.periodic(const Duration(milliseconds: 500), (_) {
      final g2 = widget.g2;
      final gesture = g2.lastGesture;
      final source = g2.lastGestureSource;
      final at = g2.lastGestureAt;
      final control = g2.lastGestureControlSummary;
      final decoded = g2.lastDecodedGesture;
      final decodedType = g2.lastDecodedGestureType;
      final decodedConsumed = g2.lastDecodedGestureConsumed;
      final decodedAt = g2.lastDecodedGestureAt;
      final parts = <String>[
        if (decoded != null)
          'decoded "$decoded" type=$decodedType '
              'consumed=$decodedConsumed '
              'at ${_formatTime(decodedAt ?? DateTime.now())}',
        if (gesture != null) 'visible "$gesture"',
        if (source != null) 'source $source',
        if (at != null) 'at ${_formatTime(at)}',
        if (control != null) 'ctrl: $control',
      ];
      final next = parts.isEmpty
          ? 'waiting for gestures...'
          : parts.join(' • ');
      if (mounted && next != _gestureStatus) {
        setState(() => _gestureStatus = next);
      }
    });
  }

  void _resetGestureMonitor() {
    _gestureMonitor?.cancel();
    _gestureMonitor = null;
    setState(() => _gestureStatus = 'monitor cleared');
  }

  static String _formatTime(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
  }
}
