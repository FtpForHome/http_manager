import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../models/receiver_models.dart';

int? _intValue(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

class DownloadSubmitResult {
  const DownloadSubmitResult({
    required this.ok,
    required this.message,
    this.jobId,
  });

  final bool ok;
  final String message;
  final String? jobId;
}

class DownloadJobStatus {
  const DownloadJobStatus({
    required this.id,
    required this.status,
    required this.message,
    this.fileName,
    this.downloadedBytes = 0,
    this.totalBytes = -1,
  });

  final String id;
  final String status;
  final String message;
  final String? fileName;
  final int downloadedBytes;
  final int totalBytes;

  int? get progress =>
      totalBytes > 0 ? min(100, downloadedBytes * 100 ~/ totalBytes) : null;

  static DownloadJobStatus fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final status = json['status'];
    if (id is! String || status is! String) {
      throw const HttpServerException(
        'The server returned an invalid job result.',
      );
    }
    return DownloadJobStatus(
      id: id,
      status: status,
      message: json['message'] is String ? json['message'] as String : status,
      fileName: json['fileName'] is String ? json['fileName'] as String : null,
      downloadedBytes: _intValue(json['downloadedBytes']) ?? 0,
      totalBytes: _intValue(json['totalBytes']) ?? -1,
    );
  }
}

class HttpServerException implements Exception {
  const HttpServerException(this.message);

  final String message;

  @override
  String toString() => message;
}

class HttpAuthenticationException extends HttpServerException {
  const HttpAuthenticationException()
    : super('HTTP manager login failed. Check the Manager PIN.');
}

class ReceiverClient {
  static const int defaultPort = ManagerConfig.defaultPort;
  static const int alternatePort = ManagerConfig.alternatePort;
  static const int maxJobBytes = 32 * 1024;
  static const Duration _connectTimeout = Duration(seconds: 4);
  static const Duration _requestTimeout = Duration(seconds: 10);

  final Random _random = Random.secure();

  Future<ReceiverStatus> fetchStatus({
    required String ip,
    required int port,
    required String username,
    required String password,
  }) async {
    return _withPortFallback(ip, port, (candidatePort) async {
      final responseText = await _getText(
        ip: ip,
        port: candidatePort,
        path: '/api/status',
        username: username,
        password: password,
      );
      if (responseText == null) {
        throw const HttpServerException(
          'HTTP server status endpoint is unavailable.',
        );
      }
      final decoded = jsonDecode(responseText);
      if (decoded is! Map<String, dynamic>) {
        throw const HttpServerException(
          'HTTP server returned invalid status data.',
        );
      }
      return _statusFromJson(ip: ip, port: candidatePort, json: decoded);
    });
  }

  Future<DownloadJobStatus?> fetchJobStatus({
    required String ip,
    required int port,
    required String username,
    required String password,
    required String jobId,
  }) async {
    if (!_isValidJobId(jobId)) {
      throw const HttpServerException('Invalid download job ID.');
    }
    return _withPortFallback(ip, port, (candidatePort) async {
      final responseText = await _getText(
        ip: ip,
        port: candidatePort,
        path: '/api/jobs/$jobId',
        username: username,
        password: password,
        allowMissing: true,
      );
      if (responseText == null) return null;
      final decoded = jsonDecode(responseText);
      if (decoded is! Map<String, dynamic>) {
        throw const HttpServerException(
          'HTTP server returned an invalid job result.',
        );
      }
      return DownloadJobStatus.fromJson(decoded);
    });
  }

  Future<DownloadSubmitResult> sendDownload({
    required String ip,
    required int port,
    required String username,
    required String password,
    required String url,
    String? customFilename,
  }) async {
    final normalizedUrl = url.trim();
    final uri = Uri.tryParse(normalizedUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return const DownloadSubmitResult(
        ok: false,
        message: 'Enter a valid HTTP or HTTPS download URL.',
      );
    }
    final jobId = _newJobId();
    final filename = customFilename?.trim();
    final job = <String, dynamic>{
      'id': jobId,
      'url': normalizedUrl,
      if (filename != null && filename.isNotEmpty) 'fileName': filename,
    };
    final payload = utf8.encode(jsonEncode(job));
    if (payload.length > maxJobBytes) {
      return const DownloadSubmitResult(
        ok: false,
        message: 'The download request is too large.',
      );
    }

    try {
      await _withPortFallback(ip, port, (candidatePort) async {
        await _postJson(
          ip: ip,
          port: candidatePort,
          path: '/api/jobs',
          username: username,
          password: password,
          body: payload,
        );
      });
      return DownloadSubmitResult(
        ok: true,
        jobId: jobId,
        message: 'Download job $jobId sent to the HTTP server.',
      );
    } on HttpAuthenticationException catch (error) {
      return DownloadSubmitResult(ok: false, message: error.message);
    } on SocketException catch (error) {
      return DownloadSubmitResult(
        ok: false,
        message: 'Could not connect to the HTTP server: ${error.message}',
      );
    } on TimeoutException {
      return const DownloadSubmitResult(
        ok: false,
        message: 'The HTTP server did not respond in time.',
      );
    } on HttpServerException catch (error) {
      return DownloadSubmitResult(ok: false, message: error.message);
    } on Exception catch (error) {
      return DownloadSubmitResult(
        ok: false,
        message: 'Could not send the HTTP download job: $error',
      );
    }
  }

  Future<ReceiverStatus?> scanSubnetForReceiver({
    required int port,
    required String username,
    required String password,
  }) async {
    if (username.isEmpty || password.isEmpty) return null;
    final subnets = await _getPrivateSubnets();
    for (final prefix in subnets) {
      final candidates = List<String>.generate(254, (i) => '$prefix.${i + 1}');
      const batchSize = 8;
      for (var i = 0; i < candidates.length; i += batchSize) {
        final end = min(i + batchSize, candidates.length);
        final batch = candidates.sublist(i, end);
        final results = await Future.wait(
          batch.map(
            (ip) => _tryFindReceiver(
              ip: ip,
              port: port,
              username: username,
              password: password,
            ),
          ),
        );
        for (final result in results) {
          if (result != null) return result;
        }
      }
    }
    return null;
  }

  Future<ReceiverStatus?> _tryFindReceiver({
    required String ip,
    required int port,
    required String username,
    required String password,
  }) async {
    try {
      return await fetchStatus(
        ip: ip,
        port: port,
        username: username,
        password: password,
      );
    } on Exception {
      return null;
    }
  }

  Future<T> _withPortFallback<T>(
    String ip,
    int port,
    Future<T> Function(int candidatePort) operation,
  ) async {
    Object? lastConnectionError;
    for (final candidatePort in _candidatePorts(port)) {
      try {
        return await operation(candidatePort);
      } on HttpAuthenticationException {
        rethrow;
      } on SocketException catch (error) {
        lastConnectionError = error;
      } on TimeoutException catch (error) {
        lastConnectionError = error;
      }
    }
    if (lastConnectionError is SocketException) throw lastConnectionError;
    if (lastConnectionError is TimeoutException) throw lastConnectionError;
    throw const SocketException('Unable to reach the HTTP server.');
  }

  List<int> _candidatePorts(int port) {
    if (port == defaultPort) return const [defaultPort, alternatePort];
    if (port == alternatePort) return const [alternatePort, defaultPort];
    return [port];
  }

  Future<String?> _getText({
    required String ip,
    required int port,
    required String path,
    required String username,
    required String password,
    bool allowMissing = false,
  }) async {
    final client = HttpClient()..connectionTimeout = _connectTimeout;
    try {
      final request = await client
          .getUrl(Uri.parse('http://$ip:$port$path'))
          .timeout(_requestTimeout);
      request.headers.set(
        HttpHeaders.authorizationHeader,
        _basicAuth(username, password),
      );
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode == HttpStatus.unauthorized) {
        await response.drain<void>();
        throw const HttpAuthenticationException();
      }
      if (allowMissing && response.statusCode == HttpStatus.notFound) {
        await response.drain<void>();
        return null;
      }
      final body = await response.transform(utf8.decoder).join().timeout(
            _requestTimeout,
          );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpServerException('HTTP error ${response.statusCode}: $body');
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _postJson({
    required String ip,
    required int port,
    required String path,
    required String username,
    required String password,
    required List<int> body,
  }) async {
    final client = HttpClient()..connectionTimeout = _connectTimeout;
    try {
      final request = await client
          .postUrl(Uri.parse('http://$ip:$port$path'))
          .timeout(_requestTimeout);
      request.headers.set(
        HttpHeaders.authorizationHeader,
        _basicAuth(username, password),
      );
      request.headers.contentType = ContentType.json;
      request.headers.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode == HttpStatus.unauthorized) {
        await response.drain<void>();
        throw const HttpAuthenticationException();
      }
      final respBody = await response.transform(utf8.decoder).join().timeout(
            _requestTimeout,
          );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpServerException(
          'HTTP error ${response.statusCode}: $respBody',
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  String _basicAuth(String username, String password) =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  ReceiverStatus _statusFromJson({
    required String ip,
    required int port,
    required Map<String, dynamic> json,
  }) {
    final batteryJson = json['battery'];
    final battery = batteryJson is Map
        ? _intValue(batteryJson['level'])
        : _intValue(batteryJson);
    final charging = batteryJson is Map
        ? batteryJson['isCharging'] == true
        : json['isCharging'] == true;
    final actualPort = _intValue(json['httpPort']);
    final httpRunning = json['httpRunning'] != false;
    return ReceiverStatus(
      ip: ip,
      port: actualPort != null && actualPort > 0 ? actualPort : port,
      deviceName: json['device'] is String
          ? json['device'] as String
          : 'HTTP Server Phone',
      isOnline: httpRunning,
      lastSeen: DateTime.now(),
      batteryLevel: battery != null && battery >= 0 && battery <= 100
          ? battery
          : null,
      isCharging: charging,
      statusText: json['message'] is String
          ? json['message'] as String
          : httpRunning
          ? 'Connected to HTTP server'
          : 'HTTP server stopped',
    );
  }

  Future<List<String>> _getPrivateSubnets() async {
    final prefixes = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (_isPrivateLanIp(address)) {
            final parts = address.rawAddress;
            prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
          }
        }
      }
    } on SocketException {
      return const [];
    }
    return prefixes.toList();
  }

  bool _isPrivateLanIp(InternetAddress address) {
    final parts = address.rawAddress;
    if (parts.length != 4) return false;
    if (parts[0] == 10) return true;
    if (parts[0] == 192 && parts[1] == 168) return true;
    return parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31;
  }

  String _newJobId() {
    final time = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final suffix = List<String>.generate(
      10,
      (_) => _random.nextInt(36).toRadixString(36),
    ).join();
    return '${time}_$suffix';
  }

  bool _isValidJobId(String value) =>
      RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value);
}
