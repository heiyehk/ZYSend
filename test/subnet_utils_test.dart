import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/format_utils.dart';
import 'package:zysend/core/subnet_utils.dart';

void main() {
  group('inferAdjacentSubnets', () {
    test('suggests 192.168.1.0/24 when local IP is 192.168.0.x', () {
      expect(
        inferAdjacentSubnets(['192.168.0.25']),
        equals(['192.168.1.0/24']),
      );
    });

    test('suggests 192.168.0.0/24 when local IP is 192.168.1.x', () {
      expect(
        inferAdjacentSubnets(['192.168.1.88']),
        equals(['192.168.0.0/24']),
      );
    });

    test('suggests both 0 and 1 subnets when local IP is 192.168.10.x', () {
      expect(
        inferAdjacentSubnets(['192.168.10.5']),
        equals(['192.168.0.0/24', '192.168.1.0/24']),
      );
    });

    test('excludes subnets that are already local', () {
      expect(
        inferAdjacentSubnets(['192.168.0.10', '192.168.1.10']),
        isEmpty,
      );
    });
  });

  group('parseTargetExpression', () {
    test('parses single IP and IP:port', () {
      final single = parseTargetExpression('192.168.1.50');
      expect(single.length, 1);
      expect(single.first.ip, '192.168.1.50');
      expect(single.first.port, 53318);

      final withPort = parseTargetExpression('192.168.1.50:54000');
      expect(withPort.length, 1);
      expect(withPort.first.ip, '192.168.1.50');
      expect(withPort.first.port, 54000);
    });

    test('parses short subnet formats', () {
      for (final expr in [
        '192.168.1',
        '192.168.1.',
        '192.168.1.x',
        '192.168.1.*',
      ]) {
        final targets = parseTargetExpression(expr);
        expect(targets.length, 254, reason: 'Failed for $expr');
        expect(targets.first.ip, '192.168.1.1');
        expect(targets.last.ip, '192.168.1.254');
      }
    });

    test('parses CIDR /24 and /30', () {
      final slash24 = parseTargetExpression('192.168.1.0/24');
      expect(slash24.length, 254);
      expect(slash24.first.ip, '192.168.1.1');
      expect(slash24.last.ip, '192.168.1.254');

      final slash30 = parseTargetExpression('10.0.0.0/30');
      expect(slash30.map((e) => e.ip).toList(), ['10.0.0.1', '10.0.0.2']);
    });

    test('parses IP ranges', () {
      final shortRange = parseTargetExpression('192.168.1.10-15');
      expect(shortRange.length, 6);
      expect(shortRange.first.ip, '192.168.1.10');
      expect(shortRange.last.ip, '192.168.1.15');

      final fullRange = parseTargetExpression('192.168.1.20-192.168.1.22');
      expect(fullRange.map((e) => e.ip).toList(), [
        '192.168.1.20',
        '192.168.1.21',
        '192.168.1.22',
      ]);
    });

    test('rejects invalid expressions and oversized ranges', () {
      expect(parseTargetExpression('not-an-ip'), isEmpty);
      expect(parseTargetExpression('999.168.1.1'), isEmpty);
      expect(parseTargetExpression('192.168.1.0/20'), isEmpty);
      expect(parseTargetExpression('192.168.1.10:99999'), isEmpty);
      expect(validateTargetExpression('invalid'), isNotNull);
      expect(validateTargetExpression('192.168.1.0/24'), isNull);
    });
  });

  group('isSameSlash24 and URL extraction', () {
    test('detects same vs cross subnet correctly', () {
      expect(isSameSlash24('192.168.0.55', ['192.168.0.12']), isTrue);
      expect(isSameSlash24('192.168.1.55', ['192.168.0.12']), isFalse);
    });

    test('extracts URLs from chat text', () {
      final urls = extractUrls('打开这个链接 https://example.com/a?b=1，还有 http://192.168.1.2:8080/test。');
      expect(urls, [
        'https://example.com/a?b=1',
        'http://192.168.1.2:8080/test',
      ]);
    });
  });

  group('Fake-IP, virtual adapter, and broadcast helpers', () {
    test('excludes Clash Meta Fake-IP 198.18.0.0/15, loopback, and link-local', () {
      expect(isExcludedLocalIp('198.18.0.1'), isTrue);
      expect(isExcludedLocalIp('198.19.255.254'), isTrue);
      expect(isExcludedLocalIp('127.0.0.1'), isTrue);
      expect(isExcludedLocalIp('169.254.1.2'), isTrue);
      expect(isExcludedLocalIp('192.168.0.100'), isFalse);
      expect(isExcludedLocalIp('192.168.1.50'), isFalse);
      expect(isExcludedLocalIp('10.0.0.5'), isFalse);
    });

    test('detects virtual tunnel adapter names including Meta/Mihomo/sing-box', () {
      expect(isVirtualInterfaceName('Meta'), isTrue);
      expect(isVirtualInterfaceName('Mihomo'), isTrue);
      expect(isVirtualInterfaceName('sing-box tun'), isTrue);
      expect(isVirtualInterfaceName('wintun0'), isTrue);
      expect(isVirtualInterfaceName('utun3'), isTrue);
      expect(isVirtualInterfaceName('WLAN'), isFalse);
      expect(isVirtualInterfaceName('Ethernet'), isFalse);
    });

    test('computes directed /24 broadcast address', () {
      expect(toSlash24Broadcast('192.168.0.100'), '192.168.0.255');
      expect(toSlash24Broadcast('192.168.1.42'), '192.168.1.255');
      expect(toSlash24Broadcast('invalid'), isNull);
    });
  });
}
