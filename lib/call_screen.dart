import 'feature_flags.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'socket_service.dart';
import 'api_service.dart';

class CallScreen extends StatefulWidget {
  final String peerUserId;
  final String peerName;
  final bool isCaller;
  final String? incomingCallId;
  final String callType; // 'user' (varsayilan) veya 'security'
  final String? buildingId; // kapi acma icin (opsiyonel)
  const CallScreen({
    super.key,
    required this.peerUserId,
    required this.peerName,
    required this.isCaller,
    this.incomingCallId,
    this.callType = 'user',
    this.buildingId,
  });
  @override
  State<CallScreen> createState() => _CallScreenState();

  // Ayni gelen cagri icin ikinci CallScreen acilmasini engeller
  // (CallKit accept + activeCalls + socket dialog ayni anda push ediyordu).
  static final Set<String> _claimed = {};
  static bool claimIncoming(String callId) {
    if (callId.isEmpty) return false;
    if (_claimed.isNotEmpty) return false; // zaten bir gorusme ekrani acik
    _claimed.add(callId);
    return true;
  }
  static bool isActive(String callId) => callId.isNotEmpty && _claimed.contains(callId);
  static void releaseIncoming(String? callId) {
    if (callId == null) { _claimed.clear(); return; }
    _claimed.remove(callId);
  }
}

class _CallScreenState extends State<CallScreen> {
  final _localRenderer = RTCVideoRenderer();
  final _remoteRenderer = RTCVideoRenderer();

  // QR cift-kamera: kapi paneli goruntusu (ikinci "view" akisi, box'tan gelir)
  final _viewRenderer = RTCVideoRenderer();
  RTCPeerConnection? _viewPc;
  String? _viewMonitorUserId;
  bool _viewConnected = false;
  bool _viewIsMain = false; // true: kapi paneli buyuk, ziyaretci kucuk kare

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  String? _callId;
  late String _peerId = widget.peerUserId; // guvenlikte accepterId ile guncellenir
  String _status = 'Bağlanıyor...';
  bool _connected = false;
  bool _remoteSet = false; // remote description set edildi mi
  bool _sdpBusy = false; // offer/answer isleniyor (cift isleme kilidi)
  final List<RTCIceCandidate> _pendingIce = []; // remote SDP gelmeden gelen ICE'lar

  bool _micOn = true;
  bool _camOn = true;
  bool _frontCamera = true;
  bool _hasCamera = true;

  Timer? _timer;
  int _seconds = 0;

  // --- Gorusme suresi siniri (sunucudan yonetilir) ---
  Timer? _limitTimer;
  int? _remaining; // null = sinir yok
  bool _timedOut = false;
  bool _uzatmaHakki = true; // tek uzatma hakki

  final Map<String, dynamic> _iceConfig = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {
        'urls': 'turn:128.140.127.151:3478',
        'username': 'diafonturn',
        'credential': 'turnpass2026',
      },
    ],
  };

  @override
  void initState() {
    super.initState();
    _callId = widget.incomingCallId;
    _init();
  }
  Future<MediaStream?> _getLocalStreamSafe() async {
    // Kamera+mikrofon dene; kamerasız cihazda sadece ses; mikrofon da yoksa medyasız devam.
    try {
      return await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': {'facingMode': 'user'},
      });
    } catch (_) {
      try {
        return await navigator.mediaDevices.getUserMedia({'audio': true, 'video': false});
      } catch (_) {
        return null;
      }
    }
  }
  Future<void> _init() async {
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();
    await _viewRenderer.initialize();

    _localStream = await _getLocalStreamSafe();
    _localRenderer.srcObject = _localStream;
    _hasCamera = (_localStream?.getVideoTracks().isNotEmpty ?? false);
    if (!_hasCamera) _camOn = false;

    try {
      await Helper.setSpeakerphoneOn(true);
    } catch (e) {
      // bazı cihazlarda desteklenmeyebilir
    }

    // Alıcı: görüntü tercihine bak
    if (!widget.isCaller) {
      final showVideo = await ApiService.getVideoEnabled();
      if (!showVideo && (_localStream?.getVideoTracks().isNotEmpty ?? false)) {
        _localStream!.getVideoTracks().first.enabled = false;
        _camOn = false;
      }
    }

     _pc = await createPeerConnection(_iceConfig);
     if (_localStream != null) {
       _localStream!.getTracks().forEach((track) {
         _pc!.addTrack(track, _localStream!);
       });
     }
    _pc!.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        _remoteRenderer.srcObject = event.streams[0];
        setState(() { _connected = true; _status = 'Görüşülüyor'; });
        _startTimer();
      }
    };

    _pc!.onIceCandidate = (candidate) {
      if (_callId != null) {
        SocketService.emit('webrtc:ice', {
          'toUserId': _peerId,
          'callId': _callId,
          'candidate': candidate.toMap(),
        });
      }
    };

    // Socket bağlı değilse bağlan ve bekle (uygulama kapalıyken kabul durumu)
    if (!SocketService.isConnected) {
      await SocketService.connect();
      int waited = 0;
      while (!SocketService.isConnected && waited < 5000) {
        await Future.delayed(const Duration(milliseconds: 200));
        waited += 200;
      }
    }

    _setupSocketListeners();

    if (widget.isCaller) {
      _startCall();
    } else {
      setState(() { _status = '${widget.peerName} ile bağlanıyor...'; });
      SocketService.emit('call:accept', {'callId': _callId});
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });
  }

  String get _durationText {
    final m = (_seconds ~/ 60).toString().padLeft(2, '0');
    final s = (_seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // --- Sure siniri ---

  /// Sunucu 'call:limit' veya 'call:extended' gonderince calisir.
  void _startLimitCountdown(int seconds) {
    _limitTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _remaining = seconds;
      _timedOut = false;
    });
    _limitTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      final r = (_remaining ?? 0) - 1;
      setState(() => _remaining = r < 0 ? 0 : r);
      if (r <= 0) t.cancel();
    });
  }

  void _stopLimitCountdown() {
    _limitTimer?.cancel();
    _limitTimer = null;
  }

  bool get _uzatabilir => !widget.isCaller; // sadece aranan uzatabilir

  void _uzat() {
    if (_callId == null || !_uzatmaHakki) return;
    setState(() => _uzatmaHakki = false); // cift tiklama korumasi
    SocketService.emit('call:extend', {'callId': _callId});
  }

  int _limitSaniye(dynamic data, String key, int fallback) {
    if (data is Map && data[key] != null) {
      final v = data[key];
      if (v is int) return v;
      return int.tryParse(v.toString()) ?? fallback;
    }
    return fallback;
  }

  Future<void> _flushPendingIce() async {
    final list = List<RTCIceCandidate>.from(_pendingIce);
    _pendingIce.clear();
    for (final c in list) {
      try { await _pc?.addCandidate(c); } catch (_) {}
    }
  }

  void _setupSocketListeners() {
    SocketService.on('call:ringing', (data) {
      _callId = data['callId'];
    });

    // SADECE ARAYAN: kabul edildi -> offer yap
    SocketService.on('call:accepted', (data) async {
      if (!widget.isCaller) return; // alıcı offer yapmaz
      _callId = data['callId'];
      if (data['accepterId'] != null) _peerId = data['accepterId'];
      await _createOffer();
    });

    // SADECE ALICI: offer geldi -> answer yap
    SocketService.on('webrtc:offer', (data) async {
      // QR cift-kamera: kapi paneli "view" akisi -> ayri PC, ana cagriya dokunma
      if (data is Map && data['callId'] == 'view') {
        if (kDualCameraEnabled) await _handleViewOffer(data);
        return;
      }
      if (widget.isCaller) return; // arayan answer yapmaz
      if (_pc == null) return;
      if (_remoteSet || _sdpBusy) return; // ikinci offer'a ikinci answer gonderme
      _sdpBusy = true;
      await _pc!.setRemoteDescription(
        RTCSessionDescription(data['sdp']['sdp'], data['sdp']['type']),
      );
      _remoteSet = true;
      await _flushPendingIce();
      final answer = await _pc!.createAnswer();
      await _pc!.setLocalDescription(answer);
      SocketService.emit('webrtc:answer', {
        'toUserId': _peerId,
        'callId': _callId,
        'sdp': {'sdp': answer.sdp, 'type': answer.type},
      });
    });

    // SADECE ARAYAN: answer geldi -> remote set
    SocketService.on('webrtc:answer', (data) async {
      if (data is Map && data['callId'] == 'view') return; // view'da sakin cevaplayan taraf, answer almaz
      if (!widget.isCaller) return; // alıcı answer almaz
      if (_pc == null) return;
      if (_remoteSet || _sdpBusy) return; // tekrar gelen answer'i yok say (stable state hatasi)
      _sdpBusy = true;
      await _pc!.setRemoteDescription(
        RTCSessionDescription(data['sdp']['sdp'], data['sdp']['type']),
      );
      _remoteSet = true;
      await _flushPendingIce();
    });

    SocketService.on('webrtc:ice', (data) async {
      // QR cift-kamera: "view" ICE -> view PC'ye
      if (data is Map && data['callId'] == 'view') {
        if (_viewPc == null) return;
        final vc = data['candidate'];
        try {
          await _viewPc!.addCandidate(RTCIceCandidate(vc['candidate'], vc['sdpMid'], vc['sdpMLineIndex']));
        } catch (_) {}
        return;
      }
      if (_pc == null) return;
      final c = data['candidate'];
      final cand = RTCIceCandidate(c['candidate'], c['sdpMid'], c['sdpMLineIndex']);
      // Remote SDP henuz yoksa ICE'i KAYBETME, sıraya al (Android->iOS baglanamama sebebi)
      if (!_remoteSet) { _pendingIce.add(cand); return; }
      try {
        await _pc!.addCandidate(cand);
      } catch (_) {}
    });

    // QR cift-kamera: box hedef bilgisi (view offer'a kime answer donecegimiz) + durdurma
    SocketService.on('door:view-target', (data) {
      if (data is Map && data['monitorUserId'] != null) {
        _viewMonitorUserId = data['monitorUserId'].toString();
      }
    });
    SocketService.on('door:view-stop', (_) => _teardownView());

    // --- Gorusme suresi olaylari ---
    SocketService.on('call:limit', (data) {
      _startLimitCountdown(_limitSaniye(data, 'seconds', 45));
    });

    SocketService.on('call:extended', (data) {
      _startLimitCountdown(_limitSaniye(data, 'seconds', 45));
      final kalanHak = _limitSaniye(data, 'remainingExtends', 0);
      if (mounted) setState(() => _uzatmaHakki = kalanHak > 0);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Görüşme süresi uzatıldı'),
          duration: Duration(seconds: 2),
        ));
      }
    });

    SocketService.on('call:extend-denied', (_) {
      if (mounted) setState(() => _uzatmaHakki = false);
    });

    SocketService.on('call:warning', (data) {
      final r = _limitSaniye(data, 'remaining', 10);
      if (mounted) setState(() => _remaining = r);
    });

    SocketService.on('call:timeout', (_) {
      _stopLimitCountdown();
      if (mounted) {
        setState(() {
          _timedOut = true;
          _remaining = 0;
          _status = 'Görüşme süresi doldu';
        });
      }
    });

    SocketService.on('call:rejected', (_) {
      setState(() => _status = 'Çağrı reddedildi');
      Future.delayed(const Duration(seconds: 1), () => _endCall(notify: false));
    });
    SocketService.on('call:ended', (_) => _endCall(notify: false));
    SocketService.on('call:unavailable', (data) {
      setState(() => _status = (data is Map && data['reason'] != null) ? data['reason'] : 'Ulaşılamıyor');
      Future.delayed(const Duration(seconds: 2), () => _endCall(notify: false));
    });
  }

  void _startCall() {
    if (widget.callType == 'security') {
      setState(() { _status = 'Güvenlik aranıyor...'; });
      SocketService.emit('call:start-security', {});
    } else {
      setState(() { _status = '${widget.peerName} aranıyor...'; });
      SocketService.emit('call:start', {'receiverUserId': widget.peerUserId});
    }
  }

  Future<void> _createOffer() async {
    if (_pc == null) return;
    final offer = await _pc!.createOffer();
    await _pc!.setLocalDescription(offer);
    SocketService.emit('webrtc:offer', {
      'toUserId': _peerId,
      'callId': _callId,
      'sdp': {'sdp': offer.sdp, 'type': offer.type},
    });
  }

  // ---- QR cift-kamera: kapi paneli "view" akisi ----
  Future<void> _setupViewPc() async {
    _viewPc = await createPeerConnection(_iceConfig);
    // Sadece video ALIYORUZ; local track eklemiyoruz (recvonly).
    _viewPc!.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        _viewRenderer.srcObject = event.streams[0];
        if (mounted) setState(() => _viewConnected = true);
      }
    };
    _viewPc!.onIceCandidate = (c) {
      if (_viewMonitorUserId != null) {
        SocketService.emit('webrtc:ice', {
          'toUserId': _viewMonitorUserId, 'callId': 'view', 'candidate': c.toMap(),
        });
      }
    };
  }

  Future<void> _handleViewOffer(Map data) async {
    try {
      if (_viewPc == null) await _setupViewPc();
      await _viewPc!.setRemoteDescription(
        RTCSessionDescription(data['sdp']['sdp'], data['sdp']['type']),
      );
      final answer = await _viewPc!.createAnswer();
      await _viewPc!.setLocalDescription(answer);
      SocketService.emit('webrtc:answer', {
        'toUserId': _viewMonitorUserId,
        'callId': 'view',
        'sdp': {'sdp': answer.sdp, 'type': answer.type},
      });
    } catch (_) {}
  }

  // Buyuk ekran ile kucuk kare arasinda AKISI takas et (renderer'lari yerinde birak).
  void _swapViews() {
    final tmp = _remoteRenderer.srcObject;
    _remoteRenderer.srcObject = _viewRenderer.srcObject;
    _viewRenderer.srcObject = tmp;
    setState(() => _viewIsMain = !_viewIsMain);
  }

  void _teardownView() {
    try { _viewPc?.close(); } catch (_) {}
    _viewPc = null;
    try { _viewRenderer.srcObject = null; } catch (_) {}
    if (mounted) setState(() => _viewConnected = false);
  }

  void _toggleMic() {
    final tracks = _localStream?.getAudioTracks() ?? [];
    if (tracks.isNotEmpty) {
      _micOn = !_micOn;
      tracks.first.enabled = _micOn;
      setState(() {});
    }
  }

  void _toggleCam() {
    final tracks = _localStream?.getVideoTracks() ?? [];
    if (tracks.isNotEmpty) {
      _camOn = !_camOn;
      tracks.first.enabled = _camOn;
      setState(() {});
    }
  }

  void _switchCamera() async {
    final tracks = _localStream?.getVideoTracks() ?? [];
    if (tracks.isNotEmpty) {
      await Helper.switchCamera(tracks.first);
      setState(() => _frontCamera = !_frontCamera);
    }
  }

  Future<void> _openDoor() async {
    if (widget.buildingId == null) return;
    try {
      final doors = await ApiService.getDoors(widget.buildingId!);
      if (!mounted) return;
      if (doors.isEmpty) {
        // DiafonBox binasi: door adapter kaydi yok -> kutu rolesini socket ile ac.
        SocketService.emit('call:door-open', {'buildingId': widget.buildingId, 'callId': _callId});
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Kapı açıldı ✓'), backgroundColor: Colors.green));
        return;
      }
      String doorId;
      if (doors.length == 1) {
        doorId = doors[0]['id'];
      } else {
        final selected = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Hangi kapı?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
                ...doors.map((d) => ListTile(
                  leading: const Icon(Icons.meeting_room, color: Color(0xFFE63946)),
                  title: Text(d['name'] ?? 'Kapı'),
                  onTap: () => Navigator.pop(ctx, d['id'] as String),
                )),
              ],
            ),
          ),
        );
        if (selected == null) return;
        doorId = selected;
      }
      final res = await ApiService.openDoor(doorId, callId: _callId);
      if (!mounted) return;
      final ok = res['success'] == true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? 'Kapı açıldı ✓' : (res['message'] ?? 'Kapı açılamadı')),
        backgroundColor: ok ? Colors.green : Colors.orange,
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Kapı açılamadı'), backgroundColor: Colors.red,
        ));
      }
    }
  }

  void _endCall({bool notify = true}) {
    if (notify && _callId != null) {
      SocketService.emit('call:end', {'callId': _callId});
    }
    _cleanup();
    if (mounted) Navigator.pop(context);
  }

  bool _cleanedUp = false;
  void _cleanup() {
    if (_cleanedUp) return; // _endCall + dispose iki kez cagiriyordu
    _cleanedUp = true;
    CallScreen.releaseIncoming(widget.incomingCallId);
    // iOS: CallKit cagrisini kapat; yoksa activeCalls dolu kalir ve
    // uygulama her acildiginda eski cagri ekrani tekrar aciliyordu.
    if (Platform.isIOS) {
      FlutterCallkitIncoming.endAllCalls();
    }
    _timer?.cancel();
    _limitTimer?.cancel();
    SocketService.off('call:ringing');
    SocketService.off('call:accepted');
    SocketService.off('webrtc:offer');
    SocketService.off('webrtc:answer');
    SocketService.off('webrtc:ice');
    SocketService.off('call:rejected');
    SocketService.off('call:ended');
    SocketService.off('call:unavailable');
    SocketService.off('call:limit');
    SocketService.off('call:warning');
    SocketService.off('call:extended');
    SocketService.off('call:extend-denied');
    SocketService.off('call:timeout');
    SocketService.off('door:view-target');
    SocketService.off('door:view-stop');
    _localStream?.getTracks().forEach((t) => t.stop());
    _localStream?.dispose();
    _pc?.close();
    try { _viewPc?.close(); } catch (_) {}
    _localRenderer.dispose();
    _remoteRenderer.dispose();
    try { _viewRenderer.dispose(); } catch (_) {}
  }

  @override
  void dispose() {
    _cleanup();
    super.dispose();
  }

  /// Kalan sure rozeti. Son 10 sn'de buyur ve kirmiziya doner.
  Widget _kalanRozet() {
    final r = _remaining!;
    final kritik = r <= 10;
    final txt = '0:${r.toString().padLeft(2, '0')}';
    return Container(
      padding: EdgeInsets.symmetric(horizontal: kritik ? 16 : 12, vertical: kritik ? 6 : 4),
      decoration: BoxDecoration(
        color: kritik ? const Color(0xFFE63946) : Colors.black54,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_outlined,
              size: kritik ? 18 : 14,
              color: kritik ? Colors.white : Colors.white70),
          const SizedBox(width: 6),
          Text(
            txt,
            style: TextStyle(
              color: Colors.white,
              fontSize: kritik ? 20 : 14,
              fontWeight: kritik ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _remaining;
    final uzatmaGoster =
        _uzatabilir && _connected && r != null && r <= 15 && !_timedOut && _uzatmaHakki;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: _connected
                  ? RTCVideoView(_remoteRenderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
                  : Container(
                color: Colors.grey[900],
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const CircleAvatar(radius: 50, child: Icon(Icons.person, size: 50)),
                      const SizedBox(height: 20),
                      Text(widget.peerName, style: const TextStyle(color: Colors.white, fontSize: 24)),
                      const SizedBox(height: 8),
                      Text(_status, style: const TextStyle(color: Colors.white70, fontSize: 16)),
                    ],
                  ),
                ),
              ),
            ),
            if (_connected)
              Positioned(
                top: 16, left: 0, right: 0,
                child: Column(
                  children: [
                    Text(widget.peerName, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    if (r != null)
                      _kalanRozet()
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                        child: Text(_durationText, style: const TextStyle(color: Colors.white, fontSize: 14)),
                      ),
                    if (_timedOut) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                        child: const Text('Görüşme süresi doldu',
                            style: TextStyle(color: Colors.white, fontSize: 13)),
                      ),
                    ],
                  ],
                ),
              ),
            Positioned(
              top: _connected ? 70 : 16, right: 16,
              width: 110, height: 150,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _camOn
                    ? RTCVideoView(_localRenderer, mirror: _frontCamera, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
                    : Container(
                  color: Colors.grey[800],
                  child: const Center(child: Icon(Icons.videocam_off, color: Colors.white54)),
                ),
              ),
            ),
            // QR cift-kamera: ikinci kucuk kare (ana ekrandakinin TERSI). Tikla -> yer degistir.
            if (kDualCameraEnabled && _viewConnected)
              Positioned(
                top: (_connected ? 70 : 16) + 158, right: 16,
                width: 110, height: 150,
                child: GestureDetector(
                  onTap: _swapViews,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: RTCVideoView(_viewRenderer,
                              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                        ),
                        Positioned(
                          bottom: 0, left: 0, right: 0,
                          child: Container(
                            color: Colors.black54,
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(_viewIsMain ? 'Ziyaretçi' : 'Kapı',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white, fontSize: 11)),
                          ),
                        ),
                        const Positioned(
                          top: 4, right: 4,
                          child: Icon(Icons.swap_horiz, color: Colors.white70, size: 16),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // Sureyi uzat (sadece aranan taraf, son 15 sn)
            if (uzatmaGoster)
              Positioned(
                bottom: 116, left: 0, right: 0,
                child: Center(
                  child: FilledButton.icon(
                    onPressed: _uzat,
                    icon: const Icon(Icons.more_time, size: 18),
                    label: const Text('+45 sn uzat'),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black87,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                    ),
                  ),
                ),
              ),
            Positioned(
              bottom: 40, left: 0, right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _controlButton(icon: _micOn ? Icons.mic : Icons.mic_off, color: _micOn ? Colors.white24 : Colors.red, onTap: _toggleMic),
                  const SizedBox(width: 16),
                  _controlButton(icon: _camOn ? Icons.videocam : Icons.videocam_off, color: _camOn ? Colors.white24 : Colors.red, onTap: _toggleCam),
                  const SizedBox(width: 16),
                  _controlButton(icon: Icons.cameraswitch, color: Colors.white24, onTap: _switchCamera),
                  if (widget.buildingId != null) ...[
                    const SizedBox(width: 16),
                    _controlButton(icon: Icons.meeting_room, color: Colors.green, onTap: _openDoor),
                  ],
                  const SizedBox(width: 16),
                  _controlButton(icon: Icons.call_end, color: Colors.red, onTap: () => _endCall(), big: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controlButton({required IconData icon, required Color color, required VoidCallback onTap, bool big = false}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: big ? 64 : 56,
        height: big ? 64 : 56,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: big ? 32 : 26),
      ),
    );
  }
}