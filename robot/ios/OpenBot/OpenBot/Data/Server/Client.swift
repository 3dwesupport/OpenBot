//
// Created by Nitish Yadav on 15/12/22.
//

import Foundation
import Network

var client = Client()

class Client {
    private let retryDelay: TimeInterval = 2
    private let browser = Browser()
    private var endpoints: [NWEndpoint] = []
    private var nextEndpoint = 0
    private var retry: DispatchWorkItem?
    /// true while phone mode is selected
    private var isActive = false

    /// function to connect to a controller and stay connected until stop() is called.
    func start() {
        isActive = true
        browser.start { [weak self] endpoints in
            self?.endpoints = endpoints
            self?.connect()
        }
        connect()
        if sharedConnection?.isReady == true && !isClientConnected {
            // A failed web connection stopped the camera, so start it again.
            NotificationCenter.default.post(name: .clientConnected, object: nil)
        }
        startVideo()
    }

    /// function to stop reconnecting; an open connection stays open for the next start().
    func stop() {
        isActive = false
        retry?.cancel()
    }

    private func connect() {
        guard isActive, sharedConnection == nil, !endpoints.isEmpty else { return }
        retry?.cancel()
        // Take turns, so an old service that is still listed does not block the real one.
        let endpoint = endpoints[nextEndpoint % endpoints.count]
        nextEndpoint += 1
        sharedConnection = Connection(endpoint: endpoint)
    }

    private func startVideo() {
        guard isActive, sharedConnection?.isReady == true, !WebRTCDelegates.isCallActive else { return }
        _ = WebRTCDelegates()
    }

    /// called when messages can be sent to the controller.
    func connectionOpened(_ connection: Connection) {
        guard connection === sharedConnection, isActive else {
            // Phone mode was left while connecting; the next start() connects again.
            connection.close()
            return
        }
        NotificationCenter.default.post(name: .clientConnected, object: nil)
        connection.sendInitialMessages()
        WebRTCDelegates.endCall()
        startVideo()
    }

    /// called once when a connection is lost or could not be opened.
    func connectionClosed(_ connection: Connection, wasOpen: Bool) {
        guard connection === sharedConnection else { return }
        sharedConnection = nil
        let gameController = GameController.shared
        if wasOpen && gameController.selectedControlMode != ControlMode.WEB {
            if gameController.selectedControlMode == ControlMode.PHONE {
                // Do not keep driving with the last command.
                gameController.sendControlFromPhoneController(control: Control(left: 0, right: 0))
            }
            WebRTCDelegates.endCall()
            NotificationCenter.default.post(name: .clientDisConnected, object: nil)
        }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry?.cancel()
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
    }

    /// called when the video link failed; the controller may still be there.
    func videoFailed() {
        startVideo()
    }

    /// function to send the values to the connection.
    func send(message: String) {
        guard let connection = sharedConnection, connection.isReady else { return }
        connection.send(message + "\n");
    }
}
