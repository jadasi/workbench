/// Headless phone and glasses simulator with a browser front end.
///
/// ```sh
/// SIM_SERVERS='Hermes@127.0.0.1:8787' SIM_SECRET=<secret> \
///   flutter test tool/sim/phone_sim.dart
/// ```
///
/// Then open http://127.0.0.1:8790. It runs under `flutter test` because the
/// connection classes depend on Flutter's `ChangeNotifier`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'phone.dart';

void main() {
  test('phone simulator', () async {
    final env = Platform.environment;
    final secret = env['SIM_SECRET'] ?? 'synthetic-token';
    final servers = <SimServer>[
      for (final entry
          in (env['SIM_SERVERS'] ?? 'Hermes@127.0.0.1:8787').split(';'))
        _server(entry, secret),
    ];
    final phone = SimPhone();
    await phone.start(servers);
    final http = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      int.parse(env['SIM_PORT'] ?? '8790'),
    );
    stdout.writeln('simulator_ready http://127.0.0.1:${http.port}');
    final page = File('tool/sim/index.html');
    await for (final request in http) {
      try {
        await _handle(request, phone, page);
      } on Object catch (error) {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write('$error');
        await request.response.close();
      }
    }
  }, timeout: Timeout.none);
}

SimServer _server(String entry, String secret) {
  final at = entry.split('@');
  final address = at[1].split(':');
  return SimServer(
    host: address[0],
    port: int.parse(address[1]),
    secret: secret,
    agents: at[0].split(',').map((v) => v.trim()).toList(),
  );
}

Future<void> _handle(HttpRequest request, SimPhone phone, File page) async {
  final response = request.response;
  Future<void> json(Object value) async {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(value));
    await response.close();
  }

  final path = request.uri.path;
  // Loopback only, and no cross-origin form posts from other pages.
  if (request.method == 'POST' &&
      request.headers.contentType?.mimeType != 'application/json') {
    response.statusCode = HttpStatus.unsupportedMediaType;
    await response.close();
    return;
  }
  final body = request.method == 'POST'
      ? jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>
      : const <String, dynamic>{};
  switch (path) {
    case '/':
      response.headers.contentType = ContentType.html;
      response.write(await page.readAsString());
      await response.close();
    case '/frame.png':
      response.headers.contentType = ContentType('image', 'png');
      response.headers.set('Cache-Control', 'no-store');
      response.add(phone.sink.png);
      await response.close();
    case '/state':
      await json(phone.state());
    case '/say':
      final status = await phone.say('${body['text']}');
      await json(<String, Object>{'status': status});
    case '/grant':
      phone.grant(
        shareSpeech: body['shareSpeech'] as bool?,
        followUp: body['followUp'] as bool?,
      );
      await json(<String, Object>{'ok': true});
    case '/gesture':
      await json(<String, Object>{
        'handled': phone.gesture('${body['name']}'),
      });
    default:
      response.statusCode = HttpStatus.notFound;
      await response.close();
  }
}
