//
// Created by Nitish Yadav on 15/12/22.
//

import Foundation
import Network

var sharedConnection: Connection?

class Connection {

    private let connectTimeout: TimeInterval = 5
    private let heartbeatInterval: TimeInterval = 2
    private let heartbeatTimeout: TimeInterval = 8
    private let connection: NWConnection
    private let fragmentType = FragmentType.shared
    private(set) var isReady = false
    private var isClosed = false
    private var buffer = Data()
    private var timer: Timer?
    /// set by the first heartbeat, because older controllers do not send any
    private var lastHeartbeatTime: Date?

    /// initializing function; endpoint
    init(endpoint: NWEndpoint) {
        print("PeerConnection outgoing endpoint: \(endpoint)")
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 2
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.includePeerToPeer = true
        parameters.allowLocalEndpointReuse = true
        connection = NWConnection(to: endpoint, using: parameters)
        start()
    }

    /// function to start the connection
    private func start() {
        connection.stateUpdateHandler = { [weak self] newState in
            guard let self = self else { return }
            print("connection.stateUpdateHandler \(newState)")
            switch newState {
            case .ready:
                self.opened()
            case .waiting, .failed, .cancelled:
                self.close()
            default:
                break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + connectTimeout) { [weak self] in
            guard let self = self, !self.isReady else { return }
            self.close()
        }
    }

    private func opened() {
        guard !isClosed, !isReady else { return }
        isReady = true
        timer = Timer.scheduledTimer(withTimeInterval: heartbeatInterval, repeats: true) { [weak self] _ in
            self?.checkHeartbeat()
        }
        receiveMessage()
        client.connectionOpened(self)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        let wasOpen = isReady
        isReady = false
        timer?.invalidate()
        connection.stateUpdateHandler = nil
        connection.cancel()
        client.connectionClosed(self, wasOpen: wasOpen)
    }

    private func checkHeartbeat() {
        if let last = lastHeartbeatTime, Date().timeIntervalSince(last) > heartbeatTimeout {
            print("controller stopped responding")
            close()
            return
        }
        send("{\"heartbeat\":true}\n")
    }

    /// function to send data in utf8 format.
    func send(_ message: String) {
        connection.send(content: message.data(using: .utf8), contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed({ error in
            if let error = error {
                print("Connection send error: \(error)")
            }
        }))
    }

    /// function to receive incoming messages; TCP can split or join them, so only whole lines are handled.
    private func receiveMessage() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 100000) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.isClosed else { return }
            if let data = data {
                self.buffer.append(data)
                while let end = self.buffer.firstIndex(of: 0x0A) {
                    let line = self.buffer[self.buffer.startIndex..<end]
                    self.buffer.removeSubrange(self.buffer.startIndex...end)
                    if let command = String(data: line, encoding: .utf8), !command.isEmpty {
                        self.handle(command)
                    }
                }
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receiveMessage()
        }
    }

    /// function to parse a message based on the command and generate notifications resp;
    private func handle(_ command: String) {
        if command.contains("\"heartbeat\"") {
            lastHeartbeatTime = Date()
            return
        }
        if command.contains("webrtc_event") {
            // The Flutter controller sends the key without quotes.
            let json = command.replacingOccurrences(of: "{webrtc_event: ", with: "{\"webrtc_event\":")
            NotificationCenter.default.post(name: .updateDataFromControllerApp, object: json.data(using: .utf8));
            return
        }
        if command.contains("SWITCH_CAMERA") {
            NotificationCenter.default.post(name: .switchCamera, object: nil);
        }
        if command.contains("driveCmd") {
            NotificationCenter.default.post(name: .updateStringFromControllerApp, object: command);
        }
        if command.contains("command") {
            NotificationCenter.default.post(name: .updateLightsCommandFromControllerApp, object: command);
        }
    }

    /// function to parse the message for the connection and send it.
    func sendInitialMessages() {
        var msg = JSON.toString(ConnectionActiveEvent(status: .init(CONNECTION_ACTIVE: "true")));
        client.send(message: msg);
        msg = JSON.toString(VideoProtocolEvent(status: .init(VIDEO_PROTOCOL: "WEBRTC")));
        client.send(message: msg);
        msg = JSON.toString(VideoServerUrlEvent(status: .init(VIDEO_SERVER_URL: "")));
        client.send(message: msg);
        msg = JSON.toString(VideoCommandEvent(status: .init(VIDEO_COMMAND: "START")));
        client.send(message: msg);
        msg = JSON.toString(VehicleStatusEvent(status: .init(LOGS: false, NOISE: false, NETWORK: false, DRIVE_MODE: "GAME", INDICATOR_LEFT: false, INDICATOR_RIGHT: false, INDICATOR_STOP: true)));
        client.send(message: msg)
        msg = JSON.toString(FragmentTypeEvent(status: .init(FRAGMENT_TYPE: fragmentType.currentFragment)));
        client.send(message: msg);
    }
}
