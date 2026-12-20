import 'package:flutter/services.dart';

/// Posts a phone notification that opens a link from the glasses (HUD
/// contract revision 11). The wearer selects a link row on the glasses; the
/// phone shows "Open on phone" with the row label, and tapping it opens the
/// address in the browser. Nothing opens without that tap.
///
/// The address and label never reach the log.
class PhoneLinkNotifier {
  const PhoneLinkNotifier({
    MethodChannel channel = const MethodChannel(
      'dev.opensourceglasses/workbench_links',
    ),
  }) : _channel = channel;

  final MethodChannel _channel;

  /// Returns false when the platform refused or is unavailable (for
  /// example, notification permission denied).
  Future<bool> notify({required String url, required String label}) async {
    try {
      final posted = await _channel.invokeMethod<bool>(
        'notifyOpenLink',
        <String, String>{'url': url, 'label': label},
      );
      return posted ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
