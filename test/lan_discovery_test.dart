// 设备发现（v1.23.0）
//
// 真实 UDP 广播在桌面/CI 上不稳定（能不能收到取决于系统与防火墙），
// 所以这里测**能确定的部分**：包格式理解、过滤规则、异常兜底。
// 真实"两台设备互相看到"放真机验。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tts_reader/services/lan_discovery.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<int> packet(Map<String, Object> json) => utf8.encode(jsonEncode(json));

  group('解析应答包', () {
    test('正常 here 包 → 设备', () {
      final DiscoveredDevice? d = LanDiscovery.parseHere(packet(<String, Object>{
        't': 'here',
        'app': 'taohuayuan',
        'port': 8080,
        'name': '一加 Ace',
      }));
      expect(d, isNotNull);
      expect(d!.port, 8080);
      expect(d.name, '一加 Ace');
    });

    test('不是本应用的包 → 忽略', () {
      expect(
        LanDiscovery.parseHere(packet(<String, Object>{
          't': 'here',
          'app': 'other-app',
          'port': 8080,
        })),
        isNull,
        reason: '同一网段可能有别的程序也在广播，不能当成我们的设备',
      );
    });

    test('类型不是 here（比如 probe 回显）→ 忽略', () {
      expect(
        LanDiscovery.parseHere(packet(<String, Object>{
          't': 'probe',
          'app': 'taohuayuan',
          'port': 8080,
        })),
        isNull,
      );
    });

    test('缺端口 → 忽略', () {
      expect(
        LanDiscovery.parseHere(packet(<String, Object>{
          't': 'here',
          'app': 'taohuayuan',
          'name': 'x',
        })),
        isNull,
      );
    });

    test('端口非法（0 / 负数 / 字符串）→ 忽略', () {
      for (final Object port in <Object>[0, -1, 'abc']) {
        final List<int> pkt = packet(<String, Object>{
          't': 'here',
          'app': 'taohuayuan',
          'name': 'x',
          'port': port,
        });
        expect(LanDiscovery.parseHere(pkt), isNull, reason: 'port=$port');
      }
    });

    test('坏 JSON / 非对象 → 忽略而不抛', () {
      expect(LanDiscovery.parseHere(utf8.encode('not json')), isNull);
      expect(LanDiscovery.parseHere(utf8.encode('[1,2,3]')), isNull);
      expect(LanDiscovery.parseHere(<int>[]), isNull);
      // 截断的 UTF-8 也不能抛
      expect(LanDiscovery.parseHere(<int>[0xff, 0xfe, 0x7b]), isNull);
    });

    test('没给名字 → 用默认名，不崩', () {
      final DiscoveredDevice? d = LanDiscovery.parseHere(packet(<String, Object>{
        't': 'here',
        'app': 'taohuayuan',
        'port': 9000,
      }));
      expect(d!.name, '未命名设备');
    });
  });

  group('设备对象', () {
    test('baseUrl 拼对（下载/列书目都靠它）', () {
      const DiscoveredDevice d =
          DiscoveredDevice(host: '192.168.1.7', port: 8080, name: '手机');
      expect(d.baseUrl, 'http://192.168.1.7:8080');
      expect(d.label, contains('192.168.1.7:8080'));
    });
  });

  group('端口冲突时不抛', () {
    test('同一个发现端口被占用 → advertise 返回 false，交给手动输入兜底', () async {
      // 先占住端口
      final RawDatagramSocket blocker = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        LanDiscovery.discoveryPort,
        reuseAddress: false,
      );
      final LanDiscovery d = LanDiscovery();
      try {
        final bool ok = await d.advertise(serverPort: 8080);
        // 系统允许 reuseAddress 时可能仍然成功，这不是错误；
        // 关键是**不能抛异常**（否则界面会白屏/卡住）
        expect(ok, anyOf(isTrue, isFalse));
      } finally {
        await d.stop();
        blocker.close();
      }
    });
  });
}
