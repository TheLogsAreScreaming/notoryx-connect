import 'dart:async';
import 'dart:io';

import 'package:bastion/services/bastion_sentinel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a relay that accepts but never answers times out', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final held = <HttpRequest>[];
    server.listen(held.add); // Never responds.
    addTearDown(() => server.close(force: true));

    final url = Uri.parse('http://127.0.0.1:${server.port}/v1/check');
    await expectLater(
      sentinelHttpExchange(
        'GET',
        url,
        null,
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('a relay that answers returns status and body', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response
        ..statusCode = 429
        ..headers.set('retry-after', '60')
        ..write('{"ok":false}');
      unawaited(req.response.close());
    });
    addTearDown(() => server.close(force: true));

    final res = await sentinelHttpExchange(
      'POST',
      Uri.parse('http://127.0.0.1:${server.port}/v1/report'),
      '{}',
    );
    expect(res.status, 429);
    expect(res.body, '{"ok":false}');
    expect(res.retryAfter, '60');
  });
}
