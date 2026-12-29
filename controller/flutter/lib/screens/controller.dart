import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:nsd/nsd.dart';
import 'package:openbot_controller/globals.dart';
import 'package:openbot_controller/screens/controlSelector.dart';
import 'package:openbot_controller/screens/settingsDrawer.dart';
import '../utils/constants.dart';
import 'discoveringDevices.dart';

const String serviceTypeRegister = '_openbot._tcp';
const utf8encoder = Utf8Encoder();

class Controller extends StatefulWidget {
  const Controller({Key? key}) : super(key: key);

  @override
  State createState() => ControllerState();
}

class ControllerState extends State<Controller> with WidgetsBindingObserver {
  final List<Service> services = [];
  final registrations = <Registration>[];
  ServerSocket? _serverSocket;
  static const _heartbeatInterval = Duration(seconds: 2);
  static const _heartbeatTimeout = Duration(seconds: 8);
  static const _restartDelay = Duration(seconds: 2);
  Timer? _heartbeatTimer;
  DateTime _lastMessageTime = DateTime.now();
  // Older robot apps send no heartbeat, so silence only counts after the first one.
  bool _robotSendsHeartbeat = false;
  InternetAddress? _robotAddress;
  // iOS can close the listening socket while the app is in the background.
  bool _serverMayBeStale = false;
  bool _serverStarting = false;
  bool videoView = false;
  bool mirroredVideo = false;
  bool indicatorLeft = false;
  bool indicatorRight = false;
  bool isSettings = false;
  bool isTiltingPhoneMode = false;
  bool isScreenMode = false;
  String fragmentType = "";
  static const _port = 56360;

  setMirrorVideo() {
    setState(() {
      mirroredVideo = !mirroredVideo;
    });
  }

  final RTCVideoRenderer _remoteVideoRenderer = RTCVideoRenderer();
  RTCPeerConnection? _peerConnection;
  // Signaling messages are applied one at a time, so candidates never reach a peer connection
  // that is being replaced.
  Future<void> _signalingQueue = Future.value();

  // First in the queue, so an early offer waits until the video is ready.
  void videoConnection() {
    _enqueueSignaling(() async {
      await _remoteVideoRenderer.initialize();
      _peerConnection = await _createPeerConnection();
    });
  }

  void handleWebRtcEvent(type, sdp, id, label, candidate) async {
    var description = {
      "type": type,
      "sdp": sdp,
    };
    if (description["type"] == "offer") {
      _enqueueSignaling(() => _setRemoteDescription(description));
    }
    if (description["type"] == "candidate") {
      var candidateValue = {
        "id": id,
        "label": label,
        "candidate": candidate,
      };
      _enqueueSignaling(() => _addCandidate(candidateValue));
    }
  }

  void _enqueueSignaling(Future<void> Function() task) {
    _signalingQueue = _signalingQueue
        .then((_) => task())
        .catchError((e) => log("WebRTC signaling error: $e"));
  }

  Future<void> _setRemoteDescription(doc) async {
    // The robot starts a new call with a fresh offer every time it restarts video, so a second
    // offer belongs to a new call: replace the peer connection instead of renegotiating on it.
    if (await _peerConnection?.getRemoteDescription() != null) {
      final oldConnection = _peerConnection;
      await oldConnection?.close();
      await oldConnection?.dispose();
      _peerConnection = await _createPeerConnection();
    }
    RTCSessionDescription description =
        RTCSessionDescription(doc["sdp"], doc["type"]);
    await _peerConnection?.setRemoteDescription(description);
    await createAnswer();
  }

  Future<void> _addCandidate(candidateValue) async {
    dynamic candidate = RTCIceCandidate(candidateValue['candidate'],
        candidateValue['id'], candidateValue['label']);
    await _peerConnection?.addCandidate(candidate);
  }

  Future<RTCPeerConnection> _createPeerConnection() async {
    Map<String, dynamic> configuration = Constants.peerConfiguration;
    final Map<String, dynamic> offerSdpConstraints =
        Constants.offerSdpConstraints;

    RTCPeerConnection pc =
        await createPeerConnection(configuration, offerSdpConstraints);

    pc.onIceCandidate = (e) {
      if (e.candidate != null) {
        var output = {
          'type': 'candidate',
          'candidate': e.candidate.toString(),
          'sdpMid': e.sdpMid.toString(),
          'sdpMLineIndex': e.sdpMLineIndex,
        };
        final message = jsonEncode(output);
        sendMessage(message);
      }
    };

    pc.onIceConnectionState = (e) {
      log("onIceConnectionState = $e");
    };

    pc.onAddStream = (MediaStream stream) {
      _remoteVideoRenderer.srcObject = stream;
      setState(() {
        _remoteVideoRenderer;
      });
    };

    // Fallback path in case the legacy onAddStream compatibility shim doesn't
    // fire for this WebRTC build: onTrack is the canonical Unified Plan event.
    pc.onTrack = (RTCTrackEvent event) {
      if (event.track.kind == 'video' && event.streams.isNotEmpty) {
        _remoteVideoRenderer.srcObject = event.streams[0];
        setState(() {
          _remoteVideoRenderer;
        });
      }
    };

    return pc;
  }

  Future<void> createAnswer() async {
    final Map<String, dynamic> offerSdpConstraints =
        Constants.offerSdpConstraints;
    RTCSessionDescription? description =
        await _peerConnection?.createAnswer(offerSdpConstraints);
    await _peerConnection?.setLocalDescription(description!);
    var data = {
      'type': 'answer',
      'sdp': description?.sdp.toString(),
    };
    sendMessage(data);
  }

  void sendMessage(message) async {
    var newMessage = jsonEncode(message);
    clientSocket?.writeln({"webrtc_event": newMessage});
  }

  ControllerState() {
    enableLogging(LogTopic.calls);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _heartbeatTimer =
        Timer.periodic(_heartbeatInterval, (_) => _checkConnection());
    registerNewService();
    videoConnection();
    getNewDiscoverServices();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _heartbeatTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _serverMayBeStale = Platform.isIOS;
    } else if (state == AppLifecycleState.resumed) {
      // Give a robot that is still connected time to send its next heartbeat.
      _lastMessageTime = DateTime.now();
      _restartServerIfStale();
    }
  }

  Future<void> getNewDiscoverServices() async {
    final discovery = await startDiscovery('_openbot-server._tcp.');
    discovery.addServiceListener((service, status) {
      if (status == ServiceStatus.found) {
        services.add(service);
      }
    });
  }

  Future<void> registerNewService() async {
    if (_serverStarting) return;
    _serverStarting = true;
    try {
      // Listen before advertising, so a robot that is already searching is never refused.
      final server = await _bindServer();
      _serverSocket = server;
      server.listen(_handleConnection,
          onError: (e) => log("server socket error: $e"));

      final registration = await register(Service(
          name: 'OPEN_BOT_CONTROLLER',
          host: InternetAddress.anyIPv4.address,
          type: serviceTypeRegister,
          port: server.port,
          txt: Constants.textAttribute));
      setState(() {
        registrations.add(registration);
      });
    } catch (e) {
      log("could not start the controller service: $e");
      await _serverSocket?.close();
      _serverSocket = null;
      Timer(_restartDelay, registerNewService);
    } finally {
      _serverStarting = false;
    }
  }

  Future<ServerSocket> _bindServer() async {
    try {
      return await ServerSocket.bind(InternetAddress.anyIPv4, _port);
    } on SocketException {
      // The usual port is taken: use any free one, robots read it from the service.
      return ServerSocket.bind(InternetAddress.anyIPv4, 0);
    }
  }

  Future<void> _restartServerIfStale() async {
    if (!_serverMayBeStale || _serverStarting || clientSocket != null) return;
    _serverMayBeStale = false;
    for (final registration in List.of(registrations)) {
      try {
        await dismissRegistration(registration);
      } catch (e) {
        log("could not unregister: $e");
      }
    }
    await _serverSocket?.close();
    _serverSocket = null;
    await registerNewService();
  }

  void _handleConnection(Socket socket) {
    final InternetAddress address;
    try {
      address = socket.remoteAddress;
    } catch (e) {
      // The robot is already gone again.
      socket.destroy();
      return;
    }
    log('Connection from ${address.address}');
    final current = clientSocket;
    if (current != null) {
      // Same robot again means its old connection is dead. Another robot has to wait.
      if (_robotAddress != address) {
        socket.destroy();
        return;
      }
      current.destroy();
    }
    clientSocket = socket;
    _robotAddress = address;
    _lastMessageTime = DateTime.now();
    _robotSendsHeartbeat = false;

    // Write errors are reported here; the read side below handles the cleanup.
    socket.done.catchError((e) => log("socket write error: $e"));

    // TCP can split or join messages, so read whole lines.
    socket
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) => _handleLine(socket, line),
          onError: (e) => _clientLeft(socket),
          onDone: () => _clientLeft(socket),
          cancelOnError: true,
        );
  }

  void _handleLine(Socket socket, String line) {
    if (!identical(clientSocket, socket)) return;
    _lastMessageTime = DateTime.now();
    if (line.trim().isEmpty) return;
    try {
      final message = json.decode(line);
      if (message["heartbeat"] != null) {
        _robotSendsHeartbeat = true;
      }
      if (message["status"] != null) {
        processMessageFromBot(message["status"]);
      }
    } catch (e) {
      log("error in parsing msg: $e");
    }
  }

  void _clientLeft(Socket socket) {
    socket.destroy();
    // A replaced connection must not close the new one.
    if (!identical(clientSocket, socket)) return;
    clientSocket = null;
    setState(() {
      videoView = false;
    });
    _restartServerIfStale();
  }

  void _checkConnection() {
    final socket = clientSocket;
    if (socket == null) return;
    if (_robotSendsHeartbeat &&
        DateTime.now().difference(_lastMessageTime) > _heartbeatTimeout) {
      log("robot stopped responding");
      _clientLeft(socket);
      return;
    }
    socket.writeln('{"heartbeat":true}');
  }

  setDeviceConnected(status) {
    if (status == "true") {
      setState(() {
        videoView = true;
      });
    } else if (status == "false") {
      setState(() {
        videoView = false;
      });
    }
  }

  Future<void> dismissRegistration(Registration registration) async {
    setState(() {
      /// remove fast, without confirmation, to avoid "onDismissed" error.
      registrations.remove(registration);
    });

    await unregister(registration);
  }

  @override
  Widget build(BuildContext context) {
    if (videoView) {
      return MaterialApp(
        home: Stack(
          children: [
            RTCVideoView(
              _remoteVideoRenderer,
              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
              mirror: mirroredVideo,
            ),
            ControlSelector(setMirrorVideo, indicatorLeft, indicatorRight,
                services, _peerConnection, isTiltingPhoneMode, isScreenMode,fragmentType),
            Positioned(
              left: isTiltingPhoneMode ? 45 : 110,
              top: 16.0, // Adjust the top margin as needed
              child: Container(
                // padding: EdgeInsets.only(left: ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(45),
                  color: Colors.transparent,
                ),
                child: FloatingActionButton(
                    backgroundColor: Colors.white.withOpacity(0.5),
                    onPressed: () {
                      setState(() {
                        isSettings = true;
                      });
                    },
                    child: const Icon(Icons.menu, color: Color(0xFF0071C5))),
              ),
            ),
            if (isSettings)
              Stack(
                children: [
                  GestureDetector(
                    onTap: () {
                      setState(() {
                        isSettings = false;
                      });
                    },
                    child: Container(
                      color: Colors.transparent,
                    ),
                  ),
                  SettingsDrawer(
                    services,
                    (bool newTiltingMode, bool newScreenMode) {
                      setState(() {
                        isTiltingPhoneMode = newTiltingMode;
                        isScreenMode = newScreenMode;
                      });
                    },
                  ),
                ],
              ),
          ],
        ),
        debugShowCheckedModeBanner: false,
      );
    } else {
      return const MaterialApp(
        home: DiscoveringDevice(),
        debugShowCheckedModeBanner: false,
      );
    }
  }

  void processMessageFromBot(items) {
    String sdp = "";
    String type = "";
    String id = "";
    int label = 0;
    String candidate = "";
    if (items["CONNECTION_ACTIVE"] != null) {
      setDeviceConnected(items["CONNECTION_ACTIVE"]);
    }

    if (items["FRAGMENT_TYPE"] != null) {
      setState(() {
        fragmentType = items["FRAGMENT_TYPE"];
      });
    }

    if (items["VIDEO_PROTOCOL"] != null) {
      if (items["VIDEO_PROTOCOL"] == "RTSP") {
        Fluttertoast.showToast(
            msg:
                "RTSP not supported by this controller. For video, set your main app to use WebRTC.",
            toastLength: Toast.LENGTH_LONG,
            gravity: ToastGravity.BOTTOM,
            backgroundColor: Colors.grey,
            textColor: Colors.white,
            fontSize: 14);
        log("RTSP not supported by this controller. For video, set your main app to use WebRTC.");
      }
    }

    if (items["INDICATOR_LEFT"] != null) {
      if (items["INDICATOR_LEFT"] == "true") {
        setState(() {
          indicatorLeft = true;
        });
      } else {
        setState(() {
          indicatorLeft = false;
        });
      }
    }

    if (items["INDICATOR_RIGHT"] != null) {
      if (items["INDICATOR_RIGHT"] == "true") {
        setState(() {
          indicatorRight = true;
        });
      } else {
        setState(() {
          indicatorRight = false;
        });
      }
    }

    if (items["WEB_RTC_EVENT"] != null) {
      var webRTCResponse;
      if (items["WEB_RTC_EVENT"] is String) {
        webRTCResponse = json.decode(items["WEB_RTC_EVENT"]);
      } else {
        webRTCResponse = items["WEB_RTC_EVENT"];
      }
      if (webRTCResponse["type"].toString() == "offer") {
        setState(() {
          type = webRTCResponse["type"];
          sdp = webRTCResponse["sdp"];
        });
      }
      if (webRTCResponse["type"].toString() == "candidate") {
        setState(() {
          type = webRTCResponse["type"];
          id = webRTCResponse["id"];
          label = webRTCResponse["label"];
          candidate = webRTCResponse["candidate"].toString();
        });
      }
      handleWebRtcEvent(type, sdp, id, label, candidate);
    }
  }
}
