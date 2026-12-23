/// Example widget source: today's Shopify sales for a `stats` widget.
///
/// ```json
/// {"widget": "store", "kind": "stats", "title": "Store", "everySeconds": 300,
///  "command": ["dart", "run", "<repo>/tool/gateway/examples/shopify_stats.dart"]}
/// ```
///
/// Needs `SHOPIFY_STORE` (the `<name>.myshopify.com` domain) and
/// `SHOPIFY_ADMIN_TOKEN` (a custom app token with `read_orders`) in the
/// gateway's environment. The token never reaches the phone or an agent.
library;

import 'dart:convert';
import 'dart:io';

const String _query = r'''
query Recent($filter: String!, $after: String) {
  orders(first: 250, after: $after, query: $filter, sortKey: CREATED_AT) {
    pageInfo { hasNextPage endCursor }
    nodes {
      createdAt
      cancelledAt
      displayFulfillmentStatus
      currentTotalPriceSet { shopMoney { amount currencyCode } }
    }
  }
}
''';

Future<void> main() async {
  final env = Platform.environment;
  final store = env['SHOPIFY_STORE'];
  final token = env['SHOPIFY_ADMIN_TOKEN'];
  if (store == null || token == null) {
    stderr.writeln('Set SHOPIFY_STORE and SHOPIFY_ADMIN_TOKEN.');
    exit(64);
  }
  final version = env['SHOPIFY_API_VERSION'] ?? '2026-10';
  final url = Uri.parse(
    '${env['SHOPIFY_BASE_URL'] ?? 'https://$store'}'
    '/admin/api/$version/graphql.json',
  );
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final from = today.subtract(const Duration(days: 6));

  final client = HttpClient();
  final daily = List<double>.filled(7, 0);
  var orders = 0;
  var yesterdaySoFar = 0.0;
  var unfulfilled = 0;
  var currency = 'USD';
  var truncated = false;
  String? after;
  try {
    for (var page = 0; ; page++) {
      if (page == 20) {
        truncated = true;
        break;
      }
      final request = await client.postUrl(url);
      request.headers.contentType = ContentType.json;
      request.headers.set('X-Shopify-Access-Token', token);
      request.add(
        utf8.encode(
          jsonEncode({
            'query': _query,
            'variables': {
              'filter': "created_at:>='${from.toUtc().toIso8601String()}'",
              'after': after,
            },
          }),
        ),
      );
      final response = await request.close();
      final body = await utf8.decodeStream(response);
      if (response.statusCode != 200) {
        stderr.writeln('Shopify status ${response.statusCode}');
        exit(1);
      }
      final json = jsonDecode(body) as Map<String, dynamic>;
      if (json['errors'] != null) {
        stderr.writeln('Shopify returned errors; check the token scopes.');
        exit(1);
      }
      final result = json['data']['orders'] as Map<String, dynamic>;
      for (final order in result['nodes'] as List) {
        if (order['cancelledAt'] != null) continue;
        final at = DateTime.parse(order['createdAt'] as String).toLocal();
        final money = order['currentTotalPriceSet']['shopMoney'];
        final amount = double.parse(money['amount'] as String);
        currency = money['currencyCode'] as String;
        final day = DateTime(at.year, at.month, at.day);
        final index = 6 - (today.difference(day).inHours / 24).round();
        if (index < 0 || index > 6) continue;
        daily[index] += amount;
        if (index == 6) orders++;
        if (index == 5 && at.isBefore(now.subtract(const Duration(days: 1)))) {
          yesterdaySoFar += amount;
        }
        if (order['displayFulfillmentStatus'] == 'UNFULFILLED') unfulfilled++;
      }
      if (result['pageInfo']['hasNextPage'] != true) break;
      after = result['pageInfo']['endCursor'] as String;
    }
  } finally {
    client.close(force: true);
  }

  String money(double v) => v
      .round()
      .toString()
      .replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');
  final symbol = const {'USD': r'$', 'CAD': r'$', 'AUD': r'$', 'EUR': '€',
    'GBP': '£'}[currency];
  final change = yesterdaySoFar <= 0
      ? null
      : ((daily[6] / yesterdaySoFar - 1) * 100).round();
  stdout.writeln(
    jsonEncode({
      'metrics': [
        {
          'label': truncated ? 'Sales today (partial)' : 'Sales today',
          'value': money(daily[6]),
          'unit': symbol ?? ' $currency',
          if (change != null) 'delta': '${change >= 0 ? '+' : ''}$change%',
          'trend': [for (final d in daily) d.round()],
        },
        {'label': 'Orders today', 'value': '$orders'},
        {'label': 'Unfulfilled, 7 days', 'value': '$unfulfilled'},
        {'label': 'Sales, 7 days', 'value': money(daily.reduce((a, b) => a + b)),
          'unit': symbol ?? ' $currency'},
      ],
    }),
  );
}
