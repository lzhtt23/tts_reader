import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 局域网里发现「另一台装了桃花源阅读器」的设备（v1.23.0）
///
/// ## 为什么不引 mDNS 插件
///
/// `multicast_dns` / `nsd` 都要加依赖 + 原生配置，而这里的需求只是
/// 「同 WiFi 下找到同一个 app」：一条 UDP 广播就够，`dart:io` 自带。
///
/// ## 协议（极简，只在本应用之间用）
///
/// ```
/// 探测  → 广播 {"t":"probe","app":"taohuayuan"}  到 255.255.255.255:37020
/// 应答  → 单播 {"t":"here","app":"taohuayuan","port":8080,"name":"一加Ace"}
/// ```
///
/// 应答走**单播回给探测方**（不广播），避免同一网段多台设备互相刷屏。
///
/// ## 已知局限（界面必须给手动兜底）
///
/// - 不少路由器/企业 WiFi 禁广播（AP isolation），探测会 0 结果；
/// - 部分 ROM 在后台限制 socket，收不到包；
/// - 端口 37020 被别的程序占用时无法监听（退化为"只发不收"）。
///
/// 所以调用方**永远**要提供"手动输入 IP:端口"，不能只靠发现。
class LanDiscovery {
  LanDiscovery({this.port = discoveryPort});

  /// 发现端口（固定；不需要和 HTTP 端口一致）
  static const int discoveryPort = 37020;

  static const String _appTag = 'taohuayuan';

  final int port;

  RawDatagramSocket? _socket;

  /// 正在探测时，把收到的 `here` 包收进这张表（`ip:port` 去重）
  ///
  /// ⚠️ 不能用"再 listen 一次"来实现：`RawDatagramSocket` 是**单订阅流**，
  /// 第二次 listen 直接抛 "Stream has already been listened to"。
  /// 所以探测与应答共用 [_onEvent] 一个监听器。
  Map<String, DiscoveredDevice>? _probing;

  /// 探测时用来排除自己的广播
  String? _ownIp;

  /// 本机 HTTP 服务端口（被探测时回给对方）
  int advertisePort = 0;

  /// 本机显示名（被探测时回给对方）
  String deviceName = '桃花源阅读器';

  /// 解析一个 `here` 包；不是本应用的 / 不是 here / 缺端口 → null
  ///
  /// 抽成静态方法是为了**能单测**：真实 UDP 广播在 CI/桌面上不稳定，
  /// 但"包格式理解得对不对"必须能测。
  @visibleForTesting
  static DiscoveredDevice? parseHere(List<int> data) {
    try {
      final Object? decoded =
          jsonDecode(utf8.decode(data, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return null;
      if (!_isOurs(decoded) || decoded['t'] != 'here') return null;
      final Object? p = decoded['port'];
      final int? httpPort = p is num ? p.toInt() : null;
      if (httpPort == null || httpPort <= 0) return null;
      final Object? host = decoded['host'];
      final String name =
          decoded['name'] is String ? decoded['name'] as String : '未命名设备';
      return DiscoveredDevice(
        host: host is String ? host : '',
        port: httpPort,
        name: name,
      );
    } catch (_) {
      return null;
    }
  }

  /// 应用标识：用来过滤掉不相干的广播包
  static bool _isOurs(Map<String, dynamic> json) =>
      json['app'] == _appTag;

  /// 开始监听探测（服务端一侧）；[serverPort] 是本机 HTTP 端口
  Future<bool> advertise({required int serverPort, String? name}) async {
    advertisePort = serverPort;
    if (name != null && name.isNotEmpty) deviceName = name;
    final RawDatagramSocket? socket = await _ensureSocket();
    return socket != null;
  }

  Future<RawDatagramSocket?> _ensureSocket() async {
    final RawDatagramSocket? existing = _socket;
    if (existing != null) return existing;
    try {
      final RawDatagramSocket socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      socket.listen(_onEvent, onError: (Object e) {
        debugPrint('发现服务出错：$e');
      });
      _socket = socket;
      return socket;
    } catch (e) {
      // 端口被占 / 系统限制广播：不抛，调用方退化为手动连接
      debugPrint('发现服务起不来（$port）：$e');
      return null;
    }
  }

  void _onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final Datagram? dg = _socket?.receive();
    if (dg == null) return;
    Map<String, dynamic>? json;
    try {
      final Object? decoded = jsonDecode(utf8.decode(dg.data, allowMalformed: true));
      if (decoded is Map<String, dynamic>) json = decoded;
    } catch (_) {
      return; // 不相干/损坏的包，忽略
    }
    if (json == null || !_isOurs(json)) return;

    // 我是探测方：收到别人的应答
    if (json['t'] == 'here') {
      final Map<String, DiscoveredDevice>? probing = _probing;
      if (probing == null) return;
      final DiscoveredDevice? parsed = parseHere(dg.data);
      if (parsed == null) return;
      // 用**数据报来源 IP**，不信任包里的 host 字段（可被伪造）
      final String ip = dg.address.address;
      if (_ownIp != null && ip == _ownIp) return;
      probing['$ip:${parsed.port}'] = DiscoveredDevice(
        host: ip,
        port: parsed.port,
        name: parsed.name,
      );
      return;
    }

    if (json['t'] != 'probe') return;
    if (advertisePort <= 0) return;
    // 单播回给探测方
    try {
      final List<int> reply = utf8.encode(jsonEncode(<String, Object>{
        't': 'here',
        'app': _appTag,
        'port': advertisePort,
        'name': deviceName,
      }));
      _socket?.send(reply, dg.address, dg.port);
    } catch (e) {
      debugPrint('发现应答失败：$e');
    }
  }

  /// 扫一轮，收集 [timeout] 内的应答
  ///
  /// 返回结果按 `ip:port` 去重（同一台设备可能回多包）。
  Future<List<DiscoveredDevice>> probe({
    Duration timeout = const Duration(seconds: 2),
    String? ownIp,
  }) async {
    final RawDatagramSocket? socket = await _ensureSocket();
    if (socket == null) return const <DiscoveredDevice>[];

    final Map<String, DiscoveredDevice> found = <String, DiscoveredDevice>{};
    _probing = found;
    _ownIp = ownIp;

    try {
      final List<int> probePacket =
          utf8.encode(jsonEncode(<String, Object>{'t': 'probe', 'app': _appTag}));
      // 发两次：UDP 不保证送达，中间间隔一点时间，代价极小
      for (int i = 0; i < 2; i++) {
        try {
          socket.send(probePacket, InternetAddress('255.255.255.255'), port);
        } catch (e) {
          debugPrint('广播探测失败：$e');
        }
        await Future<void>.delayed(const Duration(milliseconds: 220));
      }
      await Future<void>.delayed(timeout);
    } finally {
      _probing = null;
      _ownIp = null;
    }
    return found.values.toList()
      ..sort((DiscoveredDevice a, DiscoveredDevice b) => a.name.compareTo(b.name));
  }

  Future<void> stop() async {
    final RawDatagramSocket? socket = _socket;
    _socket = null;
    if (socket == null) return;
    try {
      socket.close();
    } catch (_) {}
  }
}

/// 发现到的一台设备
class DiscoveredDevice {
  const DiscoveredDevice({
    required this.host,
    required this.port,
    required this.name,
  });

  final String host;
  final int port;
  final String name;

  String get baseUrl => 'http://$host:$port';
  String get label => '$name（$host:$port）';

  @override
  String toString() => label;
}
