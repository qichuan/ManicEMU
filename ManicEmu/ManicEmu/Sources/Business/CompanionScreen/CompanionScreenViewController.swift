//
//  CompanionScreenViewController.swift
//  ManicEmu
//
//  Full-screen UI shown on the iPhone acting as the DS/3DS bottom screen.
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//

import UIKit
import AVFoundation

final class CompanionScreenViewController: UIViewController
{
    /// Presents the companion screen full screen from the top-most view controller.
    static func show()
    {
        let navigationController = UINavigationController(rootViewController: CompanionScreenViewController())
        navigationController.modalPresentationStyle = .fullScreen
        topApplicationViewController()?.present(navigationController, animated: true)
    }

    private let client = CompanionScreenClient()

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let touchView = CompanionScreenTouchView()
    private let statusStack = UIStackView()
    private let statusLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .large)
    private let retryButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private var isConnected: Bool {
        if case .connected = self.client.state { return true }
        return false
    }

    override var prefersStatusBarHidden: Bool { self.isConnected }
    override var prefersHomeIndicatorAutoHidden: Bool { self.isConnected }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { self.isConnected ? .all : [] }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }

    override func viewDidLoad()
    {
        super.viewDidLoad()

        self.title = "DS/3DS Bottom Screen"
        self.view.backgroundColor = .black
        self.overrideUserInterfaceStyle = .dark
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(CompanionScreenViewController.close))

        // Host list
        self.tableView.dataSource = self
        self.tableView.delegate = self
        self.tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
        self.tableView.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.tableView)

        // Streamed bottom screen
        self.touchView.translatesAutoresizingMaskIntoConstraints = false
        self.touchView.touchHandler = { [weak self] point in self?.client.sendTouch(point) }
        self.view.addSubview(self.touchView)

        // Connecting / error status
        self.statusLabel.textColor = .white
        self.statusLabel.textAlignment = .center
        self.statusLabel.numberOfLines = 0
        self.activityIndicator.color = .white
        self.retryButton.setTitle("Try Again", for: .normal)
        self.retryButton.addTarget(self, action: #selector(CompanionScreenViewController.retry), for: .primaryActionTriggered)

        self.statusStack.axis = .vertical
        self.statusStack.alignment = .center
        self.statusStack.spacing = 16
        self.statusStack.translatesAutoresizingMaskIntoConstraints = false
        [self.activityIndicator, self.statusLabel, self.retryButton].forEach { self.statusStack.addArrangedSubview($0) }
        self.view.addSubview(self.statusStack)

        // Small, faint close button while connected (the navigation bar is hidden then).
        self.closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        self.closeButton.tintColor = UIColor.white.withAlphaComponent(0.35)
        self.closeButton.translatesAutoresizingMaskIntoConstraints = false
        self.closeButton.addTarget(self, action: #selector(CompanionScreenViewController.close), for: .primaryActionTriggered)
        self.view.addSubview(self.closeButton)

        NSLayoutConstraint.activate([
            self.tableView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            self.tableView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            self.tableView.topAnchor.constraint(equalTo: self.view.topAnchor),
            self.tableView.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),

            self.touchView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            self.touchView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            self.touchView.topAnchor.constraint(equalTo: self.view.topAnchor),
            self.touchView.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),

            self.statusStack.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
            self.statusStack.centerYAnchor.constraint(equalTo: self.view.centerYAnchor),
            self.statusStack.leadingAnchor.constraint(greaterThanOrEqualTo: self.view.layoutMarginsGuide.leadingAnchor),
            self.statusStack.trailingAnchor.constraint(lessThanOrEqualTo: self.view.layoutMarginsGuide.trailingAnchor),

            self.closeButton.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            self.closeButton.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor, constant: 8),
            self.closeButton.widthAnchor.constraint(equalToConstant: 44),
            self.closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        self.client.changeHandler = { [weak self] in self?.render() }
        self.client.frameHandler = { [weak self] image in self?.touchView.image = image }

        self.render()
    }

    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)

        if case .browsing = self.client.state, self.client.hosts.isEmpty
        {
            self.client.startBrowsing()
        }
    }

    override func viewDidDisappear(_ animated: Bool)
    {
        super.viewDidDisappear(animated)

        if self.isBeingDismissed || self.navigationController?.isBeingDismissed == true
        {
            self.client.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    @objc private func close()
    {
        self.client.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        self.dismiss(animated: true)
    }

    @objc private func retry()
    {
        self.client.startBrowsing()
    }

    private func render()
    {
        let state = self.client.state

        self.tableView.isHidden = true
        self.touchView.isHidden = true
        self.statusStack.isHidden = true
        self.closeButton.isHidden = true

        switch state
        {
        case .browsing:
            self.tableView.isHidden = false
            self.tableView.reloadData()

        case .connecting(let host):
            self.statusStack.isHidden = false
            self.activityIndicator.isHidden = false
            self.activityIndicator.startAnimating()
            self.retryButton.isHidden = true
            self.statusLabel.text = "Connecting to \(host.deviceName)…"

        case .connected:
            self.touchView.isHidden = false
            self.closeButton.isHidden = false

        case .failed(let message):
            self.statusStack.isHidden = false
            self.activityIndicator.stopAnimating()
            self.activityIndicator.isHidden = true
            self.retryButton.isHidden = false
            self.statusLabel.text = message
            self.touchView.image = nil
        }

        let isConnected = self.isConnected
        self.navigationController?.setNavigationBarHidden(isConnected, animated: true)

        // Keep the screen awake while acting as a game screen.
        UIApplication.shared.isIdleTimerDisabled = isConnected

        self.setNeedsStatusBarAppearanceUpdate()
        self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        self.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }
}

extension CompanionScreenViewController: UITableViewDataSource, UITableViewDelegate
{
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int
    {
        return max(self.client.hosts.count, 1)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell
    {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()

        if self.client.hosts.isEmpty
        {
            content.text = "Looking for nearby iPhones…"
            content.textProperties.color = .secondaryLabel
            cell.selectionStyle = .none

            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryType = .none
            cell.accessoryView = spinner
        }
        else
        {
            let host = self.client.hosts[indexPath.row]
            content.text = host.deviceName
            content.secondaryText = host.gameName
            cell.selectionStyle = .default
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
        }

        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String?
    {
        return "On the other iPhone, open Manic EMU → Settings, turn on “Share Bottom Screen”, then start a DS or 3DS game. Both iPhones need Wi-Fi and Bluetooth turned on, but don’t need to be on the same network."
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath)
    {
        tableView.deselectRow(at: indexPath, animated: true)

        guard indexPath.row < self.client.hosts.count else { return }
        self.client.connect(to: self.client.hosts[indexPath.row])
    }
}

/// Displays the streamed bottom screen and reports touches as normalized points.
/// Touches are tracked manually (like DeltaCore's TouchInputView) for minimal latency.
final class CompanionScreenTouchView: UIView
{
    /// DS (256×192) and 3DS (320×240) bottom screens are both 4:3.
    private static let defaultAspectRatio = CGSize(width: 4, height: 3)

    var touchHandler: ((CGPoint?) -> Void)?

    var image: UIImage? {
        get { self.imageView.image }
        set {
            let previousSize = self.imageView.image?.size
            self.imageView.image = newValue
            if newValue?.size != previousSize { self.setNeedsLayout() }
        }
    }

    private let imageView = UIImageView()

    override init(frame: CGRect)
    {
        super.init(frame: frame)

        self.backgroundColor = .black
        self.isMultipleTouchEnabled = false

        self.imageView.contentMode = .scaleToFill // Sized to an exact aspect-fit rect in layoutSubviews.
        self.addSubview(self.imageView)
    }

    required init?(coder: NSCoder)
    {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews()
    {
        super.layoutSubviews()

        var aspectRatio = Self.defaultAspectRatio
        if let size = self.imageView.image?.size, size.width > 0, size.height > 0
        {
            aspectRatio = size
        }

        self.imageView.frame = AVMakeRect(aspectRatio: aspectRatio, insideRect: self.bounds).integral
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?)
    {
        self.touchesMoved(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?)
    {
        guard let touch = touches.first else { return }

        let location = touch.location(in: self.imageView)
        let size = self.imageView.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let point = CGPoint(x: min(max(location.x / size.width, 0), 1),
                            y: min(max(location.y / size.height, 0), 1))
        self.touchHandler?(point)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?)
    {
        self.touchHandler?(nil)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?)
    {
        self.touchHandler?(nil)
    }
}
