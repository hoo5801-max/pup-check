import 'dart:convert';

import 'package:http/http.dart' as http;

/// 운송장 1건의 조회 결과
class TrackResult {
  final String trackingNumber;
  final bool found; // FedEx에 정보가 있는지
  final bool pickedUp; // PUP(픽업) 스캔 여부
  final DateTime? pickupTime;
  final String? pickupPlace;
  final String latestStatus; // 최근 상태 설명
  final String? errorMessage;

  TrackResult({
    required this.trackingNumber,
    required this.found,
    required this.pickedUp,
    this.pickupTime,
    this.pickupPlace,
    this.latestStatus = '',
    this.errorMessage,
  });
}

class FedexApi {
  final String apiKey;
  final String secretKey;
  final bool sandbox;

  String? _token;
  DateTime? _tokenExpire;

  FedexApi({required this.apiKey, required this.secretKey, this.sandbox = false});

  String get _base => sandbox ? 'https://apis-sandbox.fedex.com' : 'https://apis.fedex.com';

  Future<String> _getToken() async {
    if (_token != null && _tokenExpire != null && DateTime.now().isBefore(_tokenExpire!)) {
      return _token!;
    }
    final res = await http
        .post(
          Uri.parse('$_base/oauth/token'),
          headers: {'Content-Type': 'application/x-www-form-urlencoded'},
          body: {
            'grant_type': 'client_credentials',
            'client_id': apiKey,
            'client_secret': secretKey,
          },
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('로그인 실패(${res.statusCode}) — API Key / Secret Key를 확인하세요');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    _token = data['access_token'] as String;
    final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3600;
    _tokenExpire = DateTime.now().add(Duration(seconds: expiresIn - 120));
    return _token!;
  }

  /// 최대 30건씩 한 번에 조회
  Future<List<TrackResult>> track(List<String> numbers) async {
    final results = <TrackResult>[];
    for (var i = 0; i < numbers.length; i += 30) {
      final chunk = numbers.sublist(i, i + 30 > numbers.length ? numbers.length : i + 30);
      results.addAll(await _trackChunk(chunk));
    }
    return results;
  }

  Future<List<TrackResult>> _trackChunk(List<String> numbers) async {
    final token = await _getToken();
    final res = await http
        .post(
          Uri.parse('$_base/track/v1/trackingnumbers'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
            'X-locale': 'ko_KR',
          },
          body: jsonEncode({
            'includeDetailedScans': true,
            'trackingInfo': [
              for (final n in numbers) {
                'trackingNumberInfo': {'trackingNumber': n}
              }
            ],
          }),
        )
        .timeout(const Duration(seconds: 30));

    if (res.statusCode == 401) {
      _token = null;
      throw Exception('인증 만료 — 다시 시도하세요');
    }
    if (res.statusCode != 200) {
      throw Exception('조회 실패(${res.statusCode})');
    }

    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final complete = (data['output']?['completeTrackResults'] as List?) ?? [];

    final map = <String, TrackResult>{};
    for (final c in complete) {
      final number = (c['trackingNumber'] ?? '').toString();
      final trackResults = (c['trackResults'] as List?) ?? [];
      if (trackResults.isEmpty) continue;
      map[number] = _parse(number, trackResults.first as Map<String, dynamic>);
    }

    return [
      for (final n in numbers)
        map[n] ??
            TrackResult(
              trackingNumber: n,
              found: false,
              pickedUp: false,
              errorMessage: '응답에 이 번호가 없음',
            )
    ];
  }

  TrackResult _parse(String number, Map<String, dynamic> r) {
    final err = r['error'];
    if (err != null) {
      final code = (err['code'] ?? '').toString();
      return TrackResult(
        trackingNumber: number,
        found: false,
        pickedUp: false,
        errorMessage: code.contains('NOTFOUND') ? '조회 정보 없음 (아직 등록 안 됐거나 번호 오류)' : (err['message'] ?? code).toString(),
      );
    }

    final latest = r['latestStatusDetail'] as Map<String, dynamic>?;
    final latestText = (latest?['description'] ?? latest?['statusByLocale'] ?? '').toString();

    // 1) 스캔 이력에서 PU(Picked up) 찾기
    final scans = (r['scanEvents'] as List?) ?? [];
    for (final s in scans) {
      if ((s['eventType'] ?? '').toString().toUpperCase() == 'PU') {
        final loc = s['scanLocation'] as Map<String, dynamic>?;
        final place = [loc?['city'], loc?['countryCode']].where((e) => e != null && e.toString().isNotEmpty).join(', ');
        return TrackResult(
          trackingNumber: number,
          found: true,
          pickedUp: true,
          pickupTime: DateTime.tryParse((s['date'] ?? '').toString())?.toLocal(),
          pickupPlace: place.isEmpty ? null : place,
          latestStatus: latestText,
        );
      }
    }

    // 2) 실제 픽업 시각(ACTUAL_PICKUP)이 있으면 픽업된 것으로 봄
    final dates = (r['dateAndTimes'] as List?) ?? [];
    for (final d in dates) {
      if ((d['type'] ?? '').toString() == 'ACTUAL_PICKUP') {
        return TrackResult(
          trackingNumber: number,
          found: true,
          pickedUp: true,
          pickupTime: DateTime.tryParse((d['dateTime'] ?? '').toString())?.toLocal(),
          latestStatus: latestText,
        );
      }
    }

    return TrackResult(
      trackingNumber: number,
      found: true,
      pickedUp: false,
      latestStatus: latestText.isEmpty ? '픽업 스캔 없음' : latestText,
    );
  }
}

/// 바코드 값에서 12자리 운송장 번호를 뽑아냄
String? extractTrackingNumber(String raw) {
  final s = raw.trim();
  final compact = s.replaceAll(RegExp(r'[\s-]'), '');

  // 그대로 12자리 숫자
  if (RegExp(r'^\d{12}$').hasMatch(compact)) return compact;

  // FedEx Express 라벨의 34자리 바코드: 마지막 12자리가 운송장 번호
  if (RegExp(r'^\d{34}$').hasMatch(compact)) return compact.substring(22);

  // 2D(PDF417) 바코드: 구분자로 나눈 칸 중 12자리 숫자 칸
  final parts = s.split(RegExp(r'[\x1d\x1e\x04]'));
  for (final p in parts) {
    final t = p.trim();
    if (RegExp(r'^\d{12}$').hasMatch(t)) return t;
  }
  return null;
}
