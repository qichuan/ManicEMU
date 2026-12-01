//
//  CompanionScreenHost.swift
//  ManicEmu
//
//  Runs on the iPhone playing the game. Advertises itself to nearby Manic EMU
//  installs, streams the bottom screen to one companion iPhone, and forwards
//  that companion's touches back to the game.
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//

import UIKit
import MultipeerConnectivity

final class CompanionScreenHost: NSObject
{
    /// Called on the main queue with a normalized point, or nil when the finger lifts.
    var touchHandler: ((CGPoint?) -> Void)?

    /// Called on the main queue whenever a companion connects or disconnects.
    var connectionHandler: ((Bool) -> Void)?

    private(set) var isConnected = false {
        didSet {
            guard isConnected != oldValue else { return }
            let isConnected = self.isConnected
            DispatchQueue.main.async { [weak self] in self?.connectionHandler?(isConnected) }
        }
    }

    private let gameName: String

    private let peerID = MCPeerID(displayName: UIDevice.current.name)
    private let session: MCSession
    private var advertiser: MCNearbyServiceAdvertiser?

    private let sendQueue = DispatchQueue(label: "com.aoshuang.ManicEmu.CompanionScreenHost", qos: .userInteractive)
    private var lastSentFrame: Data?

    init(gameName: String)
    {
        self.gameName = gameName
        self.session = MCSession(peer: self.peerID, securityIdentity: nil, encryptionPreference: .required)
        super.init()

        self.session.delegate = self
    }

    deinit
    {
        self.advertiser?.stopAdvertisingPeer()
        self.session.disconnect()
    }

    func start()
    {
        guard self.advertiser == nil else { return }

        let advertiser = MCNearbyServiceAdvertiser(peer: self.peerID, discoveryInfo: ["game": String(self.gameName.prefix(100))], serviceType: CompanionScreen.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
    }

    func stop()
    {
        self.advertiser?.stopAdvertisingPeer()
        self.advertiser = nil

        if !self.session.connectedPeers.isEmpty
        {
            try? self.session.send(CompanionScreenMessage.goodbye.data, toPeers: self.session.connectedPeers, with: .reliable)
        }

        self.session.disconnect()
        self.isConnected = false
    }

    /// Sends an encoded bottom-screen frame. Safe to call from any queue.
    func send(frame jpeg: Data)
    {
        self.sendQueue.async {
            let peers = self.session.connectedPeers
            guard !peers.isEmpty else { return }

            // Skip identical frames (paused game, static menus) to save bandwidth and battery.
            guard jpeg != self.lastSentFrame else { return }
            self.lastSentFrame = jpeg

            // Unreliable: a dropped frame is better than a late one.
            try? self.session.send(CompanionScreenMessage.frame(jpeg).data, toPeers: peers, with: .unreliable)
        }
    }
}

extension CompanionScreenHost: MCNearbyServiceAdvertiserDelegate
{
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void)
    {
        // One companion at a time; the companion must speak our protocol version.
        let isCompatible = context?.first == CompanionScreen.protocolVersion
        let accept = isCompatible && self.session.connectedPeers.isEmpty
        invitationHandler(accept, accept ? self.session : nil)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error)
    {
        Log.debug("[CompanionScreen] Failed to advertise: \(error)")
    }
}

extension CompanionScreenHost: MCSessionDelegate
{
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState)
    {
        switch state
        {
        case .connected:
            self.sendQueue.async { self.lastSentFrame = nil }
            self.isConnected = true

            let hello = CompanionScreenMessage.hello(version: CompanionScreen.protocolVersion, gameName: self.gameName)
            try? session.send(hello.data, toPeers: [peerID], with: .reliable)

        case .notConnected:
            if session.connectedPeers.isEmpty
            {
                self.isConnected = false

                // Never leave a finger "stuck" down in the game.
                DispatchQueue.main.async { [weak self] in self?.touchHandler?(nil) }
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
        case .touch(let point): DispatchQueue.main.async { [weak self] in self?.touchHandler?(point) }
        case .touchEnded: DispatchQueue.main.async { [weak self] in self?.touchHandler?(nil) }
        case .hello, .frame, .goodbye: break // Host-originated; ignore.
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
