import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http_manager/models/receiver_models.dart';
import 'package:http_manager/services/receiver_client.dart';

void main() {
  test('reads HTTP status and job result and posts a download job', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final jobs = <String, Map<String, dynamic>>{};

    final subscription = server.listen((request) async {
      final auth = request.headers.value(HttpHeaders.authorizationHeader);
      final expectedAuth = 'Basic ${base64Encode(utf8.encode('http:secret'))}';
      if (auth != expectedAuth) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }

      if (request.method == 'GET' && request.uri.path == '/api/status') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'httpRunning': true,
            'httpPort': 8080,
            'device': 'Test HTTP server',
            'message': 'HTTP server running',
            'battery': {'level': 62, 'isCharging': true},
          }),
        );
        await request.response.close();
        return;
      }

      if (request.method == 'GET' && request.uri.path == '/api/jobs/job-1') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'id': 'job-1',
            'status': 'running',
            'message': 'Downloading.',
            'downloadedBytes': 512,
            'totalBytes': 2048,
          }),
        );
        await request.response.close();
        return;
      }

      if (request.method == 'POST' && request.uri.path == '/api/jobs') {
        final body = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final jobId = decoded['id'] as String;
        jobs[jobId] = decoded;
        request.response.statusCode = HttpStatus.created;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'ok': true, 'id': jobId}));
        await request.response.close();
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });

    try {
      final client = ReceiverClient();
      final status = await client.fetchStatus(
        ip: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'http',
        password: 'secret',
      );
      expect(status.isOnline, isTrue);
      expect(status.batteryLevel, 62);
      expect(status.isCharging, isTrue);
      expect(status.port, 8080);

      final jobStatus = await client.fetchJobStatus(
        ip: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'http',
        password: 'secret',
        jobId: 'job-1',
      );
      expect(jobStatus?.status, 'running');
      expect(jobStatus?.progress, 25);

      final submitted = await client.sendDownload(
        ip: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'http',
        password: 'secret',
        url: 'https://example.test/video.mp4',
        customFilename: 'movie.mp4',
      );
      expect(submitted.ok, isTrue);
      expect(jobs[submitted.jobId]?['url'], 'https://example.test/video.mp4');
      expect(jobs[submitted.jobId]?['fileName'], 'movie.mp4');
    } finally {
      await subscription.cancel();
      await server.close(force: true);
    }
  });

  test('ManagerConfig defaults to HTTP port 8080 and username http', () {
    final config = ManagerConfig.fromJson({
      'serverIp': '192.168.1.25',
      'password': 'secret',
    });
    expect(config.serverIp, '192.168.1.25');
    expect(config.port, ManagerConfig.defaultPort);
    expect(config.username, 'http');
    expect(config.password, 'secret');
  });
}
