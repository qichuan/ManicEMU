//
//  CompanionScreenClient.swift
//  ManicEmu
//
//  Runs on the iPhone acting as the DS/3DS bottom screen. Finds nearby hosts,
//  receives the streamed bottom screen, and sends touches back.
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//

import UIKit
import MultipeerConnectivity

final class CompanionScreenClient: NSObject
{
    struct Host: Identifiable, Hashable
    {
        let peerID: MCPeerID
        let gameName: String?

        var id: MCPeerID { self.peerID }
        var deviceName: String { self.peerID.displayName }
    }

    enum State: Equatable
    {
        case browsing
        case connecting(Host)
        case connected(Host, gameName: String?)
        case failed(String)
    }

    /// Called on the main queue whenever `hosts` or `state` changes.
    var changeHandler: (() -> Void)?
    
    /// Called on the main queue with each decoded bottom-screen frame.
    var frameHandler: ((UIImage) -> Void)?
    
    private(set) var hosts: [Host] = [] {
        didSet { self.changeHandler?() }
    }
    
    private(set) var state: State = .browsing {
        didSet { self.changeHandler?() }
    }

    private let peerID = MCPeerID(displayName: UIDevice.current.name)
    private var session: MCSession?
    private var browser: MCNearbyServiceBrowser?

    private let decodeQueue = DispatchQueue(label: "com.aoshuang.ManicEmu.CompanionScreenClient", qos: .userInteractive)

    func startBrowsing()
    {
        self.disconnect()

        let browser = MCNearbyServiceBrowser(peer: self.peerID, serviceType: CompanionScreen.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser

        self.hosts = []
        self.state = .browsing
    }

    func connect(to host: Host)
    {
        guard let browser else { return }

        let session = MCSession(peer: self.peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session

        self.state = .connecting(host)
        browser.invitePeer(host.peerID, to: session, withContext: Data([CompanionScreen.protocolVersion]), timeout: 15)
    }

    func stop()
    {
        self.browser?.stopBrowsingForPeers()
        self.browser = nil
        self.disconnect()
    }

    func sendTouch(_ point: CGPoint?)
    {
        guard let session, let peer = session.connectedPeers.first else { return }

        let message: CompanionScreenMessage
        if let point
        {
            message = .touch(point)
        }
        else
        {
            message = .touchEnded
        }

        // Reliable (ordered) so a "finger lifted" can never arrive before the last move.
        try? session.send(message.data, toPeers: [peer], with: .reliable)
    }
}

private extension CompanionScreenClient
{
    func disconnect()
    {
        self.sendTouch(nil)
        self.session?.disconnect()
        self.session = nil
    }

    func handleDisconnect(reason: String?)
    {
        DispatchQueue.main.async {
            if let reason
            {
                self.state = .failed(reason)
            }
            else
            {
                self.state = .browsing
            }

            self.session = nil
        }
    }
}

extension CompanionScreenClient: MCNearbyServiceBrowserDelegate
{
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?)
    {
        let host = Host(peerID: peerID, gameName: info?["game"])

        DispatchQueue.main.async {
            self.hosts.removeAll { $0.peerID == peerID }
            self.hosts.append(host)
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID)
    {
        DispatchQueue.main.async {
            self.hosts.removeAll { $0.peerID == peerID }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error)
    {
        DispatchQueue.main.async {
            self.state = .failed(error.localizedDescription)
        }
    }
}

extension CompanionScreenClient: MCSessionDelegate
{
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState)
    {
        switch state
        {
        case .connected:
            DispatchQueue.main.async {
                guard session === self.session else { return }

                let host = self.hosts.first { $0.peerID == peerID } ?? Host(peerID: peerID, gameName: nil)
                self.state = .connected(host, gameName: host.gameName)
            }

        case .notConnected:
            DispatchQueue.main.async {
                guard session === self.session else { return }

                switch self.state
                {
                case .connecting: self.handleDisconnect(reason: NSLocalizedString("Couldn’t connect. Make sure a DS or 3DS game is running on the other iPhone and “Share Bottom Screen” is on in Manic EMU’s settings.", comment: ""))
                case .connected: self.handleDisconnect(reason: NSLocalizedString("The other iPhone disconnected.", comment: ""))
                default: break
                }
            }

        case .connecting: break
        @unknown default: break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID)
    {
        guard let message = CompanionScreenMessage(data: data) else { return }

        switch message
        {
        case .frame(let jpeg):
            self.decodeQueue.async {
                // Decode off the main thread; UIImageView then just blits the bitmap.
                guard let image = UIImage(data: jpeg)?.preparingForDisplay() ?? UIImage(data: jpeg) else { return }
                DispatchQueue.main.async { self.frameHandler?(image) }
            }

        case .hello(let version, let gameName):
            DispatchQueue.main.async {
                guard version == CompanionScreen.protocolVersion else {
                    self.handleDisconnect(reason: NSLocalizedString("The other iPhone is running a different version of Manic EMU.", comment: ""))
                    session.disconnect()
                    return
                }

                if case .connected(let host, _) = self.state
                {
                    self.state = .connected(host, gameName: gameName)
                }
            }

        case .goodbye:
            DispatchQueue.main.async {
                self.handleDisconnect(reason: NSLocalizedString("The game on the other iPhone ended.", comment: ""))
                session.disconnect()
            }

        case .touch, .touchEnded: break // Companion-originated; ignore.
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
