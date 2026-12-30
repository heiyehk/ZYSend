import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/services/update_service.dart';

void main() {
  test('compareSemver handles leading v, equal versions, and prereleases', () {
    expect(compareSemver('0.0.1', '0.0.2'), lessThan(0));
    expect(compareSemver('v0.1.0', '0.0.9'), greaterThan(0));
    expect(compareSemver('1.0.0', 'v1.0.0'), equals(0));
    expect(compareSemver('0.1.0-beta.1', '0.1.0'), lessThan(0));
    expect(compareSemver('0.1.0', '0.1.0-alpha'), greaterThan(0));
    expect(compareSemver('1.2.3+45', '1.2.3'), equals(0));
  });

  test('parseReleaseResponse detects update available', () {
    final body = jsonEncode({
      'tag_name': 'v0.0.2',
      'html_url': 'https://github.com/heiyehk/ZYSend/releases/tag/v0.0.2',
      'body': 'Bug fixes and improvements',
    });
    final res = UpdateService.parseReleaseResponse(
      statusCode: 200,
      body: body,
      currentVersion: '0.0.1',
    );
    expect(res.status, UpdateCheckStatus.updateAvailable);
    expect(res.latestVersion, '0.0.2');
    expect(
      res.releaseUrl,
      'https://github.com/heiyehk/ZYSend/releases/tag/v0.0.2',
    );
    expect(res.releaseNotes, 'Bug fixes and improvements');
  });

  test('parseReleaseResponse reports up-to-date on equal version and 404', () {
    final equalRes = UpdateService.parseReleaseResponse(
      statusCode: 200,
      body: jsonEncode({'tag_name': 'v0.0.1'}),
      currentVersion: '0.0.1',
    );
    expect(equalRes.status, UpdateCheckStatus.upToDate);

    final notFoundRes = UpdateService.parseReleaseResponse(
      statusCode: 404,
      body: '{"message":"Not Found"}',
      currentVersion: '0.0.1',
    );
    expect(notFoundRes.status, UpdateCheckStatus.upToDate);
  });

  test('parseReleaseResponse returns error on HTTP failure or bad JSON', () {
    final httpErr = UpdateService.parseReleaseResponse(
      statusCode: 503,
      body: 'Unavailable',
      currentVersion: '0.0.1',
    );
    expect(httpErr.status, UpdateCheckStatus.error);

    final jsonErr = UpdateService.parseReleaseResponse(
      statusCode: 200,
      body: 'not-json',
      currentVersion: '0.0.1',
    );
    expect(jsonErr.status, UpdateCheckStatus.error);
  });
}
