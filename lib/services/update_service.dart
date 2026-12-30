import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum UpdateCheckStatus {
  upToDate,
  updateAvailable,
  error,
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.latestVersion,
    this.releaseUrl,
    this.releaseNotes,
    this.errorMessage,
  });

  final UpdateCheckStatus status;
  final String currentVersion;
  final String? latestVersion;
  final String? releaseUrl;
  final String? releaseNotes;
  final String? errorMessage;
}

/// Compares two semantic version strings (optional leading `v` or prerelease suffix).
/// Returns negative if [a] < [b], zero if equal, positive if [a] > [b].
int compareSemver(String a, String b) {
  final parsedA = _parseSemver(a);
  final parsedB = _parseSemver(b);
  for (var i = 0; i < 3; i++) {
    if (parsedA.parts[i] != parsedB.parts[i]) {
      return parsedA.parts[i].compareTo(parsedB.parts[i]);
    }
  }
  if (parsedA.prerelease == parsedB.prerelease) return 0;
  // A stable release ranks newer than a prerelease of the same version triple.
  if (parsedA.prerelease == null) return 1;
  if (parsedB.prerelease == null) return -1;
  return parsedA.prerelease!.compareTo(parsedB.prerelease!);
}

({List<int> parts, String? prerelease}) _parseSemver(String raw) {
  var cleaned = raw.trim();
  if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
    cleaned = cleaned.substring(1);
  }
  final plusIdx = cleaned.indexOf('+');
  if (plusIdx >= 0) cleaned = cleaned.substring(0, plusIdx);
  String? prerelease;
  final dashIdx = cleaned.indexOf('-');
  if (dashIdx >= 0) {
    prerelease = cleaned.substring(dashIdx + 1);
    cleaned = cleaned.substring(0, dashIdx);
  }
  final segments = cleaned.split('.');
  final parts = <int>[0, 0, 0];
  for (var i = 0; i < 3 && i < segments.length; i++) {
    parts[i] = int.tryParse(segments[i].trim()) ?? 0;
  }
  return (parts: parts, prerelease: prerelease);
}

class UpdateService {
  const UpdateService();

  static const String repoUrl = 'https://github.com/heiyehk/ZYSend';
  static const String releasesUrl = 'https://github.com/heiyehk/ZYSend/releases';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/heiyehk/ZYSend/releases/latest';

  static UpdateCheckResult parseReleaseResponse({
    required int statusCode,
    required String body,
    required String currentVersion,
  }) {
    if (statusCode == 404) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        releaseUrl: releasesUrl,
      );
    }
    if (statusCode < 200 || statusCode >= 300) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: 'HTTP $statusCode',
      );
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'Invalid response format',
        );
      }
      final rawTag = ((decoded['tag_name'] as String?) ?? '').trim();
      if (rawTag.isEmpty) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
          latestVersion: currentVersion,
          releaseUrl: releasesUrl,
        );
      }
      final normalizedLatest =
          rawTag.startsWith('v') || rawTag.startsWith('V')
              ? rawTag.substring(1)
              : rawTag;
      final htmlUrl =
          ((decoded['html_url'] as String?) ?? releasesUrl).trim();
      final notes = ((decoded['body'] as String?) ?? '').trim();
      final cmp = compareSemver(normalizedLatest, currentVersion);
      if (cmp > 0) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.updateAvailable,
          currentVersion: currentVersion,
          latestVersion: normalizedLatest,
          releaseUrl: htmlUrl.isEmpty ? releasesUrl : htmlUrl,
          releaseNotes: notes.isEmpty ? null : notes,
        );
      }
      return UpdateCheckResult(
        status: UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        latestVersion: normalizedLatest,
        releaseUrl: htmlUrl.isEmpty ? releasesUrl : htmlUrl,
      );
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: e.toString(),
      );
    }
  }

  Future<UpdateCheckResult> checkForUpdate({
    required String currentVersion,
    HttpClient? client,
  }) async {
    final ownsClient = client == null;
    final http = client ?? HttpClient();
    try {
      http.connectionTimeout = const Duration(seconds: 10);
      final req = await http
          .getUrl(Uri.parse(latestReleaseApiUrl))
          .timeout(const Duration(seconds: 10));
      req.headers.set(HttpHeaders.userAgentHeader, 'ZYSend/$currentVersion');
      req.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      return parseReleaseResponse(
        statusCode: res.statusCode,
        body: body,
        currentVersion: currentVersion,
      );
    } on TimeoutException {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: 'Request timed out',
      );
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: e.toString(),
      );
    } finally {
      if (ownsClient) {
        http.close(force: true);
      }
    }
  }
}
