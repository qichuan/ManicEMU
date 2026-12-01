//
//  CompanionScreenMessage.swift
//  ManicEmu
//
//  Wire format shared by CompanionScreenHost (the iPhone running the game)
//  and CompanionScreenClient (the iPhone acting as the DS/3DS bottom screen).
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CoreGraphics

enum CompanionScreen
{
    /// Bonjour service type. Must be ≤ 15 chars, lowercase ASCII letters, digits and hyphens.
    /// Info.plist NSBonjourServices must list `_manic-2scr._tcp` and `_manic-2scr._udp`.
    static let serviceType = "manic-2scr"

    /// Bumped whenever the wire format changes; mismatched peers refuse to pair.
    static let protocolVersion: UInt8 = 1

    /// Frames per second streamed from host to companion.
    static let framesPerSecond: Double = 30

    static let jpegQuality: CGFloat = 0.6
    
    /// Captured frames wider than this are downscaled before encoding (2× native 3DS bottom screen).
    static let maxFrameWidth: CGFloat = 640
}

enum CompanionScreenMessage
{
    /// Host → companion, sent once on connect.
    case hello(version: UInt8, gameName: String)

    /// Host → companion. JPEG of the DS or 3DS bottom screen.
    case frame(Data)

    /// Host → companion. The game ended or the host stopped sharing.
    case goodbye

    /// Companion → host. Normalized (0...1) position on the bottom screen.
    case touch(CGPoint)

    /// Companion → host. Finger lifted.
    case touchEnded
}

extension CompanionScreenMessage
{
    private enum Kind: UInt8
    {
        case hello = 0
        case frame = 1
        case goodbye = 2
        case touch = 10
        case touchEnded = 11
    }

    var data: Data {
        var data = Data()

        switch self
        {
        case .hello(let version, let gameName):
            data.append(Kind.hello.rawValue)
            data.append(version)
            data.append(Data(gameName.utf8))

        case .frame(let jpeg):
            data.append(Kind.frame.rawValue)
            data.append(jpeg)

        case .goodbye:
            data.append(Kind.goodbye.rawValue)

        case .touch(let point):
            data.append(Kind.touch.rawValue)
            data.append(contentsOf: Float32(point.x).bitPattern.littleEndianBytes)
            data.append(contentsOf: Float32(point.y).bitPattern.littleEndianBytes)

        case .touchEnded:
            data.append(Kind.touchEnded.rawValue)
        }

        return data
    }

    init?(data: Data)
    {
        guard let first = data.first, let kind = Kind(rawValue: first) else { return nil }
        let payload = data.dropFirst()

        switch kind
        {
        case .hello:
            guard let version = payload.first else { return nil }
            let gameName = String(decoding: payload.dropFirst(), as: UTF8.self)
            self = .hello(version: version, gameName: gameName)

        case .frame:
            self = .frame(Data(payload))

        case .goodbye:
            self = .goodbye

        case .touch:
            guard payload.count == 8 else { return nil }
            let bytes = Array(payload)
            let x = Float32(bitPattern: UInt32(littleEndianBytes: bytes[0..<4]))
            let y = Float32(bitPattern: UInt32(littleEndianBytes: bytes[4..<8]))

            // Reject garbage rather than forwarding NaNs into the emulator.
            guard x.isFinite, y.isFinite else { return nil }
            self = .touch(CGPoint(x: min(max(CGFloat(x), 0), 1), y: min(max(CGFloat(y), 0), 1)))

        case .touchEnded:
            self = .touchEnded
        }
    }
}

private extension UInt32
{
    var littleEndianBytes: [UInt8] {
        let value = self.littleEndian
        return [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }

    init(littleEndianBytes bytes: ArraySlice<UInt8>)
    {
        var value: UInt32 = 0
        for (index, byte) in bytes.enumerated()
        {
            value |= UInt32(byte) << (8 * UInt32(index))
        }
        self = value
    }
}
