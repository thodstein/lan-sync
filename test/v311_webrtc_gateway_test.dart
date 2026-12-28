import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/sync/chat/webrtc_gateway.dart';

void main() {
  group('WebRTC конфигурация и signaling-модели', () {
    test('ICE/STUN/TURN и iceTransportPolicy для LAN и relay-only', () {
      const servers = <WebRtcIceServer>[
        WebRtcIceServer(urls: <String>['stun:stun.example.test:3478']),
        WebRtcIceServer(
          urls: <String>[
            'turn:turn.example.test:3478?transport=udp',
            'turns:turn.example.test:5349?transport=tcp',
          ],
          username: 'user',
          credential: 'secret',
        ),
      ];
      final lan = const WebRtcConfiguration(
        iceServers: servers,
        video: true,
      ).toRtcConfiguration();
      expect(lan['iceTransportPolicy'], 'all');
      expect(lan['sdpSemantics'], 'unified-plan');
      final list = lan['iceServers'] as List<dynamic>;
      expect(list.length, 2);
      expect(list[0], <String, dynamic>{'urls': 'stun:stun.example.test:3478'});
      expect(list[1], <String, dynamic>{
        'urls': <String>[
          'turn:turn.example.test:3478?transport=udp',
          'turns:turn.example.test:5349?transport=tcp',
        ],
        'username': 'user',
        'credential': 'secret',
      });

      final relay = const WebRtcConfiguration(
        iceServers: servers,
        relayOnly: true,
      ).toRtcConfiguration();
      expect(relay['iceTransportPolicy'], 'relay');
      expect(
        DeviceWebRtcGateway.buildRtcConfiguration(
          const WebRtcConfiguration(iceServers: servers, relayOnly: true),
        )['iceTransportPolicy'],
        'relay',
      );
    });

    test('пустые серверы и пустые учётные данные не попадают в конфиг', () {
      final config = const WebRtcConfiguration().toRtcConfiguration();
      expect(config['iceServers'], isEmpty);
      expect(config['iceTransportPolicy'], 'all');
      const server = WebRtcIceServer(
        urls: <String>['stun:stun.example.test:3478'],
        username: '',
        credential: '',
      );
      expect(server.toRtcIceServer(), <String, dynamic>{
        'urls': 'stun:stun.example.test:3478',
      });
      expect(
        DeviceWebRtcGateway.buildRtcConfiguration(
          const WebRtcConfiguration(iceServers: <WebRtcIceServer>[server]),
        )['iceTransportPolicy'],
        'all',
      );
    });

    test('SDP-описание: разбор и валидация типов', () {
      final offer = WebRtcSessionDescription.tryParse(<String, dynamic>{
        'type': 'offer',
        'sdp': 'v=0\r\n',
      });
      expect(offer, isNotNull);
      expect(offer!.type, 'offer');
      expect(offer.toJson(), <String, dynamic>{
        'type': 'offer',
        'sdp': 'v=0\r\n',
      });
      expect(WebRtcSessionDescription.tryParse(null), isNull);
      expect(WebRtcSessionDescription.tryParse('sdp'), isNull);
      expect(
        WebRtcSessionDescription.tryParse(<String, dynamic>{
          'type': 'offer',
          'sdp': 42,
        }),
        isNull,
      );
      expect(
        WebRtcSessionDescription.tryParse(<String, dynamic>{
          'type': '',
          'sdp': 'v=0',
        }),
        isNull,
      );
    });

    test('ICE-кандидат: сериализация и защита от неверных типов', () {
      const candidate = WebRtcIceCandidate(
        candidate: 'candidate:1 1 udp 2122260223 192.168.1.2 50000 typ host',
        sdpMid: '0',
        sdpMLineIndex: 0,
        usernameFragment: 'ufrag',
      );
      final json = candidate.toJson();
      expect(json['candidate'], candidate.candidate);
      expect(json['sdpMid'], '0');
      expect(json['sdpMLineIndex'], 0);
      expect(json['usernameFragment'], 'ufrag');
      final parsed = WebRtcIceCandidate.tryParse(json);
      expect(parsed, isNotNull);
      expect(parsed!.candidate, candidate.candidate);
      expect(parsed.sdpMid, '0');
      expect(parsed.sdpMLineIndex, 0);
      expect(parsed.usernameFragment, 'ufrag');

      expect(WebRtcIceCandidate.tryParse(null), isNull);
      expect(
        WebRtcIceCandidate.tryParse(<String, dynamic>{'candidate': ''}),
        isNull,
      );
      expect(
        WebRtcIceCandidate.tryParse(<String, dynamic>{
          'candidate': 'candidate:1',
          'sdpMLineIndex': '0',
        }),
        isNull,
      );
      expect(
        WebRtcIceCandidate.tryParse(<String, dynamic>{
          'candidate': 'candidate:1',
          'sdpMid': 0,
        }),
        isNull,
      );
    });
  });
}
